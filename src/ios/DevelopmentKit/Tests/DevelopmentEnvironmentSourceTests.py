#!/usr/bin/env python3
"""Linux-only source/schema/Swift-parser checks, NOT an iOS semantic build.
Run: python3 src/ios/DevelopmentKit/Tests/DevelopmentEnvironmentSourceTests.py -v
XCTest behavioral cases live in DevelopmentEnvironmentTests.swift for Xcode.
"""
from pathlib import Path
import re
import unittest
import tree_sitter
import tree_sitter_swift

BASE = Path(__file__).resolve().parents[1]
ROOT = BASE.parents[2]
NATIVE = ROOT / "DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol"
FILES = sorted(BASE.glob("DevelopmentEnvironment*.swift"))
TEXT = {p.name: p.read_text() for p in FILES}
ALL = "\n".join(TEXT.values())
REQUESTS = {
    "ToolchainStatusRequest": "Toolchain", "ToolchainCatalogRequest": "Toolchain",
    "ToolchainSetupRequest": "Toolchain", "ToolchainRemoveRequest": "Toolchain",
    "ToolchainSelfTestRequest": "Toolchain", "ToolchainSetDefaultRequest": "Toolchain",
    "SDKListRequest": "SDK", "SDKImportRequest": "SDK", "SDKRemoveRequest": "SDK",
    "EnvironmentAttachRequest": "Environment", "EnvironmentCancelRequest": "Environment",
    "TransferInspectRequest": "Transfer", "TransferImportRequest": "Transfer", "TransferExportRequest": "Transfer",
}

class EnvironmentSourceTests(unittest.TestCase):
    def test_swift_parser_all_new_sources_and_xctest(self):
        parser = tree_sitter.Parser(tree_sitter.Language(tree_sitter_swift.language()))
        for path in FILES + [Path(__file__).with_name("DevelopmentEnvironmentTests.swift")]:
            with self.subTest(file=path.name):
                self.assertFalse(parser.parse(path.read_bytes()).root_node.has_error)

    def test_entry_is_parameterless_and_main_actor(self):
        source = TEXT["DevelopmentEnvironmentView.swift"]
        self.assertIn("@MainActor struct DevelopmentEnvironmentView: View", source)
        self.assertIn("@StateObject private var model = DevelopmentEnvironmentModel()", source)
        self.assertNotRegex(source.split("struct DevelopmentEnvironmentValue")[0], r"\binit\([^)]*:")

    def test_every_used_request_is_native_and_operation_is_unchanged(self):
        actual = set(re.findall(r"\b(\w+Request)\s*\(", ALL))
        self.assertEqual(actual, set(REQUESTS))
        for request, document in REQUESTS.items():
            native = (NATIVE / "Operations" / (document + ".swift")).read_text()
            with self.subTest(request=request):
                self.assertRegex(native, r"public struct " + request + r": (?:OperationRequest|TaskAttachRequest|TaskCancelRequest)")
                block = native.split("public struct " + request, 1)[1].split("\n}", 1)[0]
                self.assertRegex(block, r"public static let operation = AppOperation\.\w+")

    def test_protocol_requests_not_handwritten_json_or_transport(self):
        for forbidden in ["ApelinService", "DaemonClient", "sendUntyped", "DevelopmentRuntime.shared", "MinisDevRequest", "URLSession", "Process("]:
            self.assertNotIn(forbidden, ALL)
        self.assertEqual(ALL.count('DevelopmentAPI.sendRaw(operation: "environmentPrepare", payload: ["swift": swift])'), 1)
        without_host_orchestration = ALL.replace('DevelopmentAPI.sendRaw(operation: "environmentPrepare", payload: ["swift": swift])', '')
        self.assertNotIn("sendRaw(", without_host_orchestration)
        self.assertIn("DevelopmentAPI.send(request)", ALL)

    def test_no_local_support_inference(self):
        policy = TEXT["DevelopmentEnvironmentLogic.swift"]
        self.assertIn("product.unsupportedReason == nil", policy)
        self.assertIn("product.supportsSwift == true && product.swiftUnavailableReason == nil", policy)
        for forbidden in ["HostCPU", "ProcessInfo", "UIDevice", "#if", "operatingSystemVersion"]:
            self.assertNotIn(forbidden, ALL)

    def test_clt_and_swift_gray_reasons_displayed_separately(self):
        catalog = TEXT["DevelopmentEnvironmentCatalog.swift"]
        self.assertIn(".disabled(product.unsupportedReason != nil)", catalog)
        self.assertIn("if let reason = product.unsupportedReason", catalog)
        self.assertIn("if let reason = product.swiftUnavailableReason", catalog)
        self.assertIn(".disabled(!DevelopmentEnvironmentPolicy.canSelectSwift(product))", catalog)

    def test_current_retarget_installed_mark_reuses_original_rule(self):
        logic = TEXT["DevelopmentEnvironmentLogic.swift"]
        self.assertIn("!record.predatesCurrentRetarget", logic)
        self.assertIn("$0.kind == .swift && $0.selfCheckPassed == true", logic)
        original = (ROOT / "DevKit/Apelin/Apelin/Interface/Settings/Environment/ToolchainCatalogController.swift").read_text()
        self.assertIn("!record.predatesCurrentRetarget", original)
        self.assertIn("$0.kind == .swift && $0.selfCheckPassed == true", original)

    def test_actual_default_is_read_not_optimistically_set(self):
        self.assertIn("model.toolchains.defaultID == record.id", TEXT["DevelopmentEnvironmentView.swift"])
        self.assertNotRegex(ALL, r"defaultID\s*=(?!=)")
        self.assertIn("SDKVersionLimit.allows", TEXT["DevelopmentEnvironmentLogic.swift"])

    def test_native_sources_read_with_network_flags(self):
        model = TEXT["DevelopmentEnvironmentModel.swift"]
        self.assertIn("SDKListRequest(includeSources: true, readSources: true)", model)
        self.assertIn("SDKListRequest(includeSources: true)", model)
        self.assertIn("source.branches = old.branches", model)

    def test_all_source_states_and_original_offers_retained(self):
        ui = TEXT["DevelopmentEnvironmentSDKSources.swift"]
        for property in ["row.source.url", "row.source.enabled", "row.source.branchPrefix", "row.source.note", "row.source.problem", "row.source.branches"]:
            self.assertIn(property, ui)
        self.assertIn(".repository(url: source.url, branch: branch)", ui)
        self.assertIn(".disabled(!source.enabled || installed || model.submitting)", ui)
        self.assertNotIn("filter(\\.enabled)", ui)
        self.assertIn("occurrences[key, default: 0]", TEXT["DevelopmentEnvironmentLogic.swift"])

    def test_import_all_native_source_variants(self):
        ui = TEXT["DevelopmentEnvironmentImport.swift"]
        for text in [".url(url)", ".repository(url: url, branch: originalBranch)", ".file(DescriptorSlot(index: 0))", ".inbox(path: cleanInbox)", ".package(DescriptorSlot(index: 0))"]:
            self.assertIn(text, ui)
        self.assertIn("inspection?.importable == true", ui)
        self.assertIn("inspection?.summary.kind == kind", ui)
        self.assertIn("inspectedInbox == cleanInbox", ui)

    def test_descriptor_and_folder_integration_fail_closed(self):
        files = TEXT["DevelopmentEnvironmentFiles.swift"]
        self.assertIn("static var sendWithInput: InputSender?", files)
        self.assertIn("return try await DevelopmentAPI.send(request, inputURL: file.inputURL)", files)
        self.assertIn("try file.validateURLIdentity()", files)
        self.assertIn("OwnedDescriptor.duplicating(file.descriptor.rawValue)", files)
        self.assertIn("O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK", files)
        self.assertIn("metadata.st_mode & S_IFMT == S_IFREG", files)
        self.assertIn("static var importSDKFolder", files)
        self.assertNotIn("DataFolder.app", files)
        self.assertNotIn("FileManager.default.copyItem", files)
        self.assertNotIn("FileManager.default.copyItem", TEXT["DevelopmentEnvironmentImport.swift"])

    def test_folder_import_is_coordinated_temporary_archive_and_real_fd(self):
        source = TEXT["DevelopmentEnvironmentFolderImport.swift"]
        self.assertIn("options: .forUploading", source)
        self.assertIn("FileManager.default.temporaryDirectory", source)
        self.assertIn("SDKImportRequest(source: .file(DescriptorSlot(index: 0))), inputURL: prepared", source)
        self.assertIn("defer { try? FileManager.default.removeItem(at: prepared) }", source)
        self.assertNotIn(".inbox(path:", source)

    def test_environment_handles_use_persistent_task_store(self):
        source = TEXT["DevelopmentEnvironmentModel.swift"]
        self.assertIn("DevelopmentTaskStore.shared.tasks.filter", source)
        self.assertIn("DevelopmentTaskStore.shared.add(handle, title: title, projectID: nil)", source)
        self.assertIn("tasks = Array(tasks.prefix(100))", source)

    def test_transfer_inspects_same_open_file_before_import(self):
        ui = TEXT["DevelopmentEnvironmentImport.swift"]
        self.assertIn("TransferInspectRequest(source: .file(DescriptorSlot(index: 0)), fileName: file.fileName)", ui)
        self.assertIn("TransferImportRequest(source: .file(DescriptorSlot(index: 0)), fileName: file.fileName, kind: kind)", ui)
        self.assertIn("guard validInspection", ui)

    def test_attach_wait_cursor_and_terminal_drain(self):
        tasks = TEXT["DevelopmentEnvironmentTasks.swift"]
        logic = TEXT["DevelopmentEnvironmentLogic.swift"]
        self.assertIn("while !Task.isCancelled && !snapshot.finished", tasks)
        self.assertIn("afterSeq: snapshot.cursor, waitMilliseconds: 20_000", tasks)
        self.assertIn("next.finished = batch.finished && batch.state.isTerminal", logic)
        self.assertIn("guard next.cursor == batch.lastSeq", logic)
        self.assertIn("event.seq.rawValue == next.cursor.rawValue + 1", logic)
        self.assertIn("self = next", logic)

    def test_local_lifecycle_never_calls_remote_cancel(self):
        tasks = TEXT["DevelopmentEnvironmentTasks.swift"]
        following = tasks.split("func follow() async", 1)[1].split("func cancelRemote()", 1)[0]
        self.assertNotIn("EnvironmentCancelRequest(taskID:", following)
        self.assertNotIn("cancelRemote()", tasks.split(".task(id: retry)", 1)[1].split(".alert", 1)[0])
        self.assertNotRegex(tasks, r"onDisappear[^\n]*cancelRemote")
        self.assertIn("guard followToken == token else { return }", following)
        self.assertIn("try Task.checkCancellation()", following)

    def test_errors_have_safe_read_or_listener_retry_not_mutation_retry(self):
        tasks = TEXT["DevelopmentEnvironmentTasks.swift"]
        self.assertIn("retry += 1", tasks)
        self.assertIn(".task(id: retry)", tasks)
        self.assertIn("if !Task.isCancelled && followToken == token", tasks)
        model = TEXT["DevelopmentEnvironmentModel.swift"]
        self.assertNotIn("while", model)
        self.assertIn("if success == true { await refresh() }", model)

    def test_real_results_and_unknown_event_payloads_are_presented(self):
        logic = TEXT["DevelopmentEnvironmentLogic.swift"]
        tasks = TEXT["DevelopmentEnvironmentTasks.swift"]
        for key in ["toolchain", "sdk", "export"]:
            self.assertIn('result?["' + key + '"]', logic)
        self.assertIn("payload?[\"result\"]", logic)
        self.assertIn("DevelopmentEnvironmentField.flatten(event.payload)", tasks)
        self.assertIn("model.snapshot.warnings", tasks)
        self.assertIn("model.snapshot.message", tasks)
        self.assertIn("omittedEvents", tasks)

    def test_export_share_is_contained_in_isolated_exports(self):
        files = TEXT["DevelopmentEnvironmentFiles.swift"]
        self.assertIn("folder.exports.resolvingSymlinksInPath()", files)
        self.assertIn('url.path.hasPrefix(base.path + "/")', files)
        self.assertIn(".isRegularFileKey", files)

    def test_ios16_surface_has_no_ios17_only_conveniences(self):
        for forbidden in ["ContentUnavailableView", "@Observable", "navigationDestination(item:", "onChange(of: mode, initial:"]:
            self.assertNotIn(forbidden, ALL)
        self.assertIn("NavigationStack", ALL)

    def test_behavioral_xctest_cases_authored(self):
        test = Path(__file__).with_name("DevelopmentEnvironmentTests.swift").read_text()
        self.assertGreaterEqual(len(re.findall(r"func test\w+", test)), 13)
        for case in ["testEveryRealTerminalStateAndDrainFlag", "testTypedRequestsRoundTripActualCodableSources", "testLocalListenerCancellationNeverCancelsRemoteTask", "testGappedAndMismatchedBatchCannotAdvanceCursorOrPartialState"]:
            self.assertIn(case, test)

if __name__ == "__main__":
    unittest.main()
