//
//  WebLoadError.swift
//  Minis
//
//  [T-ios-webview-error-ui] Shared Safari-style error model + overlay for the
//  built-in WKWebViews. When a page fails to load (DNS not found, host
//  unreachable, offline, timeout, TLS error, …) WKWebView is left showing a
//  blank white/black page with no indication of what happened. This gives all
//  three built-in web surfaces (chat link preview, markdown link preview, and
//  the agent browser) a consistent icon + short message + Retry, mirroring what
//  Safari shows.
//

import Foundation
import SwiftUI
import UIKit
import WebKit

/// A normalized, user-facing description of a web navigation failure.
struct WebLoadError: Equatable {
    let title: String
    let message: String
    let systemImage: String
    /// The URL that failed, so a Retry can reload exactly it.
    let failedURL: URL?
    let diagnostic: String?

    init(title: String, message: String, systemImage: String, failedURL: URL?, diagnostic: String? = nil) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.failedURL = failedURL
        self.diagnostic = diagnostic
    }

    /// Build from a WebKit/Foundation navigation error. Returns nil for the
    /// benign "cancelled" cases (e.g. a load superseded by another, or a
    /// policy-cancelled non-http scheme handed off to the system) so the UI
    /// doesn't flash an error for a normal in-flight cancellation.
    init?(error: Error, failedURL: URL? = nil) {
        let ns = error as NSError

        // NSURLErrorCancelled (-999) and WKError frame-load-interrupted (102)
        // fire for superseded / policy-cancelled loads that are not real
        // failures — e.g. a non-http scheme handed off to the system, or a
        // load replaced by a newer one. Don't surface an error for those.
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return nil }
        if ns.domain == WKError.errorDomain, ns.code == 102 { return nil }

        // Prefer the URL WebKit reports in the error, then the caller's hint.
        let urlFromError = ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        self.failedURL = urlFromError ?? failedURL
        self.diagnostic = "\(ns.domain) (\(ns.code)): \(ns.localizedDescription)"

        // Map the most common URLError codes to Safari-style copy. Anything
        // else falls through to a generic message that still names the host.
        let host = self.failedURL?.host
        switch (ns.domain, ns.code) {
        case (NSURLErrorDomain, NSURLErrorCannotFindHost),
             (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
            title = AppLocalized("Cannot Open Page")
            message = host.map {
                AppLocalized("Minis can’t open the page because it can’t find the server “\($0)”.")
            } ?? AppLocalized("Minis can’t open the page because it can’t find the server.")
            systemImage = "wifi.exclamationmark"

        case (NSURLErrorDomain, NSURLErrorCannotConnectToHost):
            title = AppLocalized("Cannot Open Page")
            message = AppLocalized("Minis can’t open the page because it can’t connect to the server.")
            systemImage = "wifi.exclamationmark"

        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet),
             (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
             (NSURLErrorDomain, NSURLErrorInternationalRoamingOff),
             (NSURLErrorDomain, NSURLErrorDataNotAllowed):
            title = AppLocalized("You Are Not Connected to the Internet")
            message = AppLocalized("The page couldn’t load because you’re not connected to the internet.")
            systemImage = "wifi.slash"

        case (NSURLErrorDomain, NSURLErrorTimedOut):
            title = AppLocalized("The Connection Timed Out")
            message = host.map {
                AppLocalized("The server “\($0)” took too long to respond.")
            } ?? AppLocalized("The server took too long to respond.")
            systemImage = "clock.badge.exclamationmark"

        case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate),
             (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
             (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid),
             (NSURLErrorDomain, NSURLErrorClientCertificateRejected),
             (NSURLErrorDomain, NSURLErrorClientCertificateRequired):
            title = AppLocalized("This Connection Is Not Private")
            message = host.map {
                AppLocalized("Minis can’t verify the identity of the server “\($0)”.")
            } ?? AppLocalized("Minis can’t verify the identity of the server.")
            systemImage = "lock.slash"

        case (NSURLErrorDomain, NSURLErrorUnsupportedURL),
             (NSURLErrorDomain, NSURLErrorBadURL):
            title = AppLocalized("Cannot Open Page")
            message = AppLocalized("The address isn’t valid.")
            systemImage = "exclamationmark.triangle"

        default:
            title = AppLocalized("Cannot Open Page")
            message = host.map {
                AppLocalized("A problem occurred loading “\($0)”.")
            } ?? AppLocalized("A problem occurred while loading this page.")
            systemImage = "exclamationmark.triangle"
        }
    }
}

/// Visible loading state shown while a sheet is attaching or WebKit is fetching.
/// It prevents a dark/transparent WKWebView surface from looking like a dead page.
struct WebLoadingOverlay: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text(AppLocalized("正在加载页面…"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(AppLocalized("请稍候"))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground).opacity(0.92))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(AppLocalized("正在加载页面"))
    }
}

/// Centered Safari-style error card shown over a blank WKWebView, with Retry.
struct WebLoadErrorOverlay: View {
    let error: WebLoadError
    let onRetry: () -> Void
    @State private var copiedDetail = false

    /// Everything the user sees plus the report block, so a pasted message is
    /// self-describing without the screenshot around it.
    private func fullReport(_ diagnostic: String) -> String {
        var out = "Minis 网页错误\n"
        out += "标题：\(error.title)\n"
        out += "说明：\(error.message)\n"
        if let url = error.failedURL {
            let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let origin = [c?.scheme, c?.host].compactMap { $0 }.joined(separator: "://")
            out += "网址来源：\(origin.isEmpty ? "未解析" : origin)（路径与参数已省略）\n"
        }
        out += "版本：\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
        out += " (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))\n"
        out += String(repeating: "=", count: 48) + "\n"
        out += diagnostic
        return out
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: error.systemImage)
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.secondary)
            Text(error.title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(error.message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let diagnostic = error.diagnostic {
                DisclosureGroup("错误详情") {
                    VStack(alignment: .leading, spacing: 8) {
                        // The overlay is the only place this text exists. It used
                        // to be selectable-only, so reporting it meant retyping
                        // dozens of lines by hand; one tap now hands over the
                        // whole block, title and message included, ready to send.
                        Button {
                            UIPasteboard.general.string = fullReport(diagnostic)
                            copiedDetail = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copiedDetail = false }
                        } label: {
                            Label(copiedDetail ? "已复制" : "复制全部详情",
                                  systemImage: copiedDetail ? "checkmark.circle.fill" : "doc.on.doc")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        // Several lines now (system / process / memory / sandbox /
                        // signature). Without a scroll view the later ones fall off
                        // the screen, which is exactly the half that answers the
                        // question.
                        ScrollView {
                            Text(diagnostic)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 320)
                    }
                }
            }
            Button(action: onRetry) {
                Label("重试", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .padding(.top, 2)
        }
        .padding(28)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
