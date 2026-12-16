// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ApelinCore
import ApelinProtocol

/// Native dynamic extensions, without a model worker. The host validates the
/// installed manifest and parameters; Minis binds its returned session to the
/// captured caller because all Minis chats share the host's app identity.
actor DevelopmentNativeToolHosts {
    static let shared = DevelopmentNativeToolHosts()
    static let names: Set<String> = ["toolHostOpen", "toolHostCall", "toolHostClose"]
    private struct Session {
        let caller: DevelopmentCaller
        let opened: ToolHostOpenResponse
    }
    private var sessions: [String: Session] = [:]
    private var opening: [DevelopmentCaller: Int] = [:]
    private var busy: Set<String> = []
    /// Constraint 5: what a request id already published, and which ids have an
    /// unknown outcome. Bounded; an id is never published twice.
    private var publishedFiles: [String: [[String: Any]]] = [:]
    private var publishedOrder: [String] = []
    private var unreplayable: Set<String> = []
    typealias Send = @Sendable (AppOperation, JSONValue, [OwnedDescriptor]) async throws -> (JSONValue, [OwnedDescriptor])

    static func schema() -> [[String: Any]] {
        [
            ["operation": "toolHostOpen", "allowed_keys": ["id"], "example": ["id": "<installed-agent-tool-manifest-id>"],
             "notes": "无需模型账号。id必须来自实际安装的动态工具扩展manifest；extensionList仅是项目模板目录，不是agent-tools目录。host校验安装manifest/可执行文件后返回真实sessionID与tools原始schema；不得猜测ID。会话仅属发起caller，运行时重启后不可接管。"],
            ["operation": "toolHostCall", "allowed_keys": ["sessionID", "tool", "arguments", "timeoutSeconds", "input", "output"],
             "example": ["sessionID": "<returned-session-id>", "tool": "<returned-tool-name>", "arguments": [:],
                         "input": [["index": 0]]] as [String: Any],
             "notes": "仅可调用自己Open返回的session及工具，arguments遵循返回的原始manifest schema。附件用描述符槽位：input/output 各自是 [{\"index\":0}] 形式的数组，只允许 index 整数；路径、SID、host 路径、容器 URL、授权字段一律拒绝。input 槽位选择本次调用已路由的只读描述符（0=该次 input_path，最多1个），daemon 侧 fstat 校验普通文件/非符号链接/≤50 MiB。output 槽位指定把第 N 个返回附件发布到 workspace，其余发布到 attachments。返回附件字节由 App 写入 0600 独占暂存文件，仅在扩展正常返回后以同目录硬链接原子发布（不覆盖同名文件），发布结果 {name,target,bytes,sha256,minis_url}。同一 request id 不重复发布；未知结果不重放。"],
            ["operation": "toolHostClose", "allowed_keys": ["sessionID"], "example": ["sessionID": "<returned-session-id>"],
             "notes": "关闭当前caller打开的真实动态扩展会话；禁止接管别会话sessionID。不自动重试未知结果。"]
        ]
    }

    private func value<T: Encodable>(_ object: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONCoding.encode(object), options: [.fragmentsAllowed])
    }

    func execute(_ name: String, fields: [String: JSONValue], input: OwnedDescriptor?,
                 ticket: MinisDevRequest, send: Send) async throws -> Any {
        try ticket.check()
        // Constraint 1: only these keys, and an attachment can only ever be a
        // slot ({"index":N}). A path, a SID, a host path, a container URL or an
        // authorization field is not in any allow-list, so it is refused here.
        guard let row = Self.schema().first(where: { $0["operation"] as? String == name }),
              let allowed = row["allowed_keys"] as? [String], Set(fields.keys).isSubset(of: Set(allowed)) else {
            throw MinisDevFailure(code: "bad_request", message: "动态工具拒绝未知字段、host身份字段及路径形式的附件；附件只能写描述符槽位，请先读取schema。")
        }
        // Only toolHostCall carries bytes; open and close take none.
        if name != "toolHostCall" {
            guard input == nil, fields["input"] == nil, fields["output"] == nil else {
                throw MinisDevFailure(code: "bad_request", message: "\(name) 不接受附件槽位或输入描述符。")
            }
        }
        if name == "toolHostOpen" {
            guard let id = fields["id"]?.stringValue, !id.isEmpty, id.utf8.count <= 256 else {
                throw MinisDevFailure(code: "bad_request", message: "需要实际安装的动态工具manifest ID。")
            }
            guard sessions.values.filter({ $0.caller == ticket.caller }).count + opening[ticket.caller, default: 0] < 16 else {
                throw MinisDevFailure(code: "tool_host_limit", message: "当前caller已打开16个动态工具会话，请先关闭。")
            }
            opening[ticket.caller, default: 0] += 1
            defer { opening[ticket.caller, default: 0] -= 1 }
            // extensionList is the project-template catalog, not agent-tools.
            // The authoritative installed tool manifest is read by host.open.
            let permissions = DevelopmentNativePermissions.current
            if permissions.mode == .confirm {
                try await DevelopmentApprovalGate.shared.request(operation: name,
                    details: "启动已安装动态工具扩展：\(id)\n扩展以mobile运行，原生host校验manifest和可执行文件。", ticket: ticket, requiresEveryTime: true)
            }
            try DevelopmentNativePermissions.checkUnchanged(permissions)
            try ticket.check()
            let (reply, descriptors) = try await send(.toolHostOpen, try JSONValue(encoding: ToolHostOpenRequest(id: id)), [])
            let opened = try reply.decode(ToolHostOpenResponse.self)
            guard descriptors.isEmpty, UUID(uuidString: opened.sessionID) != nil,
                  sessions[opened.sessionID] == nil,
                  Set(opened.tools.map(\.name)).count == opened.tools.count else {
                throw MinisDevFailure(code: "invalid_response", message: "动态工具返回无效会话或重复工具名；未接管该会话。")
            }
            sessions[opened.sessionID] = Session(caller: ticket.caller, opened: opened)
            return ["sessionID": opened.sessionID, "tools": try value(opened.tools), "requiresModelSignIn": false,
                    "inputAttachmentsSupported": true, "outputAttachmentBytesSupported": true] as [String: Any]
        }
        guard let id = fields["sessionID"]?.stringValue, let session = sessions[id], session.caller == ticket.caller else {
            throw MinisDevFailure(code: "tool_host_scope", message: "只能调用或关闭当前caller在本次运行时打开的动态工具会话。")
        }
        guard busy.insert(id).inserted else { throw MinisDevFailure(code: "tool_host_busy", message: "该动态工具会话正在调用或关闭，未重复提交。") }
        defer { busy.remove(id) }
        if name == "toolHostClose" {
            // Forget before awaiting: an unknown close cannot expose a stale
            // session to another call, nor be silently retried by this bridge.
            sessions.removeValue(forKey: id)
            let (reply, descriptors) = try await send(.toolHostClose, try JSONValue(encoding: ToolHostCloseRequest(sessionID: id)), [])
            guard descriptors.isEmpty else { throw MinisDevFailure(code: "invalid_response", message: "关闭动态工具不应返回附件。") }
            return try value(reply.decode(Acknowledged.self))
        }
        guard let toolName = fields["tool"]?.stringValue,
              let tool = session.opened.tools.first(where: { $0.name == toolName }) else {
            throw MinisDevFailure(code: "bad_request", message: "tool必须是此会话Open真实返回的工具名；请按返回schema填写arguments。")
        }
        // Constraint 1: slots only — {"index":N} and nothing else. No path, no
        // SID, no host path, no container URL, no authorization field.
        let inputSlots = try DevelopmentToolHostAttachments.slots(fields["input"])
        let outputSlots = try DevelopmentToolHostAttachments.slots(fields["output"])
        guard input == nil || !inputSlots.isEmpty else {
            throw MinisDevFailure(code: "bad_request", message: "本次调用携带了输入描述符，但没有 input 槽位声明它；未提交调用。")
        }
        // Constraint 5: the same request id never publishes twice, and a call
        // whose outcome is unknown is never replayed.
        if let published = publishedFiles[ticket.id] {
            throw MinisDevFailure(code: "duplicate_request",
                message: "同一 request id 已发布过附件，未重复发布；需要新文件请发起新调用。",
                details: ["published": published, "do_not_retry": true])
        }
        guard !unreplayable.contains(ticket.id) else {
            throw MinisDevFailure(code: "outcome_unknown",
                message: "该 request id 的结果未知，未重放；请先核对 attachments/workspace 中的实际文件。",
                details: ["do_not_retry": true])
        }
        let arguments = fields["arguments"] ?? .object([:])
        guard case .object = arguments else { throw MinisDevFailure(code: "bad_request", message: "动态工具arguments必须为JSON对象。") }
        var timeout: Double?
        if let raw = fields["timeoutSeconds"] {
            guard case let .number(number) = raw, number.isFinite, number > 0, number <= 1800 else {
                throw MinisDevFailure(code: "bad_request", message: "动态工具timeoutSeconds必须为大于0且不超过1800的秒数。")
            }
            timeout = number
        }
        let permissions = DevelopmentNativePermissions.current
        // Constraint 2: read-only descriptors the chat already opened in this
        // ticket's routed session directory, in slot order; the approval text
        // shows exactly the slots that go out.
        let carried = input.map { [$0] } ?? []
        let (slots, outgoing) = try DevelopmentToolHostAttachments.openInputs(inputSlots, carried: carried, ticket: ticket)
        let request = ToolHostCallRequest(sessionID: id, tool: toolName, arguments: arguments,
                                          timeoutSeconds: timeout, attachments: slots)
        let payload = try JSONValue(encoding: request)
        let detail = String(decoding: try JSONCoding.encoder(pretty: true).encode(payload), as: UTF8.self)
        // An unknown system extension may use the screen; conservatively ask
        // while screen consent is on, independently of its permission mode.
        if permissions.mode == .confirm || (permissions.mode != .full && tool.risk == .system) ||
            (permissions.asksBeforeScreen && (tool.risk == .system || ScreenConsent.program(in: tool.name + " " + tool.summary + " " + detail) != nil)) {
            try await DevelopmentApprovalGate.shared.request(operation: name,
                details: "动态工具风险：\(tool.risk.rawValue)\n原始manifest schema：\n\(String(decoding: try JSONCoding.encode(tool.schema), as: UTF8.self))\n实际调用：\n\(detail)",
                ticket: ticket, requiresEveryTime: true)
        }
        try ticket.check()
        try DevelopmentNativePermissions.checkUnchanged(permissions)
        let reply: (JSONValue, [OwnedDescriptor])
        do {
            reply = try await send(.toolHostCall, payload, outgoing)
        } catch {
            // Constraint 5: a submitted call whose result is unknown is never
            // replayed; its staging files (if any) never reach a folder.
            if ticket.didSubmitMutation { unreplayable.insert(ticket.id) }
            throw error
        }
        let response = try reply.0.decode(ToolHostCallResponse.self)
        guard reply.1.count == response.attachments.count,
              response.attachments.enumerated().allSatisfy({ $0.element.descriptor.index == $0.offset }) else {
            unreplayable.insert(ticket.id)
            throw MinisDevFailure(code: "invalid_response", message: "动态工具已调用但返回附件描述符不匹配；不可自动重放调用。")
        }
        // Constraint 3: publish only now — the extension returned normally.
        // Anything else (error, timeout, cancellation) publishes nothing and
        // leaves no staging file behind.
        var published: [DevelopmentToolHostAttachments.Published] = []
        if response.error == nil, !response.attachments.isEmpty {
            let received = response.attachments.enumerated().map { offset, attachment in
                ToolHostReceivedFile(attachment: attachment, descriptor: reply.1[offset])
            }
            do {
                published = try received.enumerated().flatMap { offset, file in
                    try DevelopmentToolHostAttachments.publish(
                        [file],
                        target: DevelopmentToolHostAttachments.target(for: offset, outputSlots: outputSlots, risk: tool.risk),
                        ticket: ticket)
                }
            } catch {
                unreplayable.insert(ticket.id)
                throw error
            }
        }
        let rows = published.map(\.json)
        publishedFiles[ticket.id] = rows
        publishedOrder.append(ticket.id)
        while publishedOrder.count > 256 {
            publishedFiles.removeValue(forKey: publishedOrder.removeFirst())
        }
        return ["response": try value(response), "attachmentDelivery": [
            "bytesDelivered": !published.isEmpty, "metadataOnly": false,
            "count": published.count, "published": rows,
            "inputSlots": slots.count,
            "message": published.isEmpty ? "此次结果没有附件字节。" : "附件字节已发布为只读文件，可直接用 minis_url 打开；不要按描述符槽位或路径访问，也不要重放本次调用。"
        ]] as [String: Any]
    }
}
