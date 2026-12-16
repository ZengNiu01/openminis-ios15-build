#!/usr/bin/env python3
"""Source-level regression checks for the iCloud document-picker attachment path.

Run from repository root: python3 test-cloud-attachment14.py
The host is Linux, so this cannot execute Apple File Provider APIs; it checks
that imports remain routed through the production coordinated/bounded API.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parent
ATT = ROOT / "src/ios/Agent/Chat/AIChatViewModel+Attachments.swift"
IO = ROOT / "src/ios/Agent/Chat/FileToolIO.swift"
PICKER = ROOT / "src/ios/Views/Chat/AIChatView/AIChatView.swift"

class CloudAttachment14(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.att = ATT.read_text()
        cls.io = IO.read_text()
        cls.picker = PICKER.read_text()

    def test_system_importer_keeps_cloud_file_support(self):
        self.assertIn(".fileImporter(", self.picker)
        self.assertIn("for url in urls", self.picker)
        self.assertIn("vm.addFileAttachment(from: url)", self.picker)
        self.assertIn("allowsMultipleSelection: true", self.picker)

    def test_placeholder_precedes_background_import_and_preserves_order(self):
        method = self.att.split("func addFileAttachment(from sourceURL:", 1)[1].split("private func startFileAttachmentImport", 1)[0]
        self.assertLess(method.index("attachments.append(placeholder)"), method.index("startFileAttachmentImport"))
        self.assertIn("InputAttachment.loadingPlaceholder(id: id", method)
        self.assertIn("cachePickedFile(data: data, fileName: name, id: id", self.att)
        self.assertIn("attachments[index].loadState = .ready", self.att)

    def test_scoped_lifetime_covers_download_and_coordinated_read(self):
        self.assertIn("startAccessingSecurityScopedResource()", self.att)
        self.assertIn("stopAccessingSecurityScopedResource()", self.att)
        self.assertIn("FileToolIO.readData(sourceURL, cancellation: cancellation)", self.att)
        self.assertIn("func readData(_ url: URL, cancellation: Cancellation)", self.io)
        self.assertIn("coordinator.coordinate(readingItemAt: url", self.io)
        self.assertIn("startDownloadingUbiquitousItem(at: url)", self.io)
        # Import does not copy the unhydrated URL directly into cache.
        self.assertNotIn("copyItem(at: sourceURL", self.att.split("func addFileAttachment(from sourceURL:", 1)[1].split("/// Add an attachment from raw data", 1)[0])

    def test_import_wait_is_bounded_and_user_removal_cancels_coordinator(self):
        self.assertRegex(self.att, r'FileToolIO\.run\([\s\S]{0,100}timeout:\s*90')
        self.assertIn("cancellation?.cancel()", self.att)
        self.assertIn("CloudAttachmentImportRegistry.shared.cancel(attachment.id)", self.att)
        self.assertIn("c?.cancel()", self.io)
        self.assertIn("cancellation.attach(coordinator)", self.io)
        self.assertIn("retryFailedFileAttachment(id:", self.att)

    def test_each_failure_is_visible_and_retry_retains_source_without_bookmark(self):
        self.assertIn("markPlaceholderFailed(id: id)", self.att)
        self.assertIn("logger.error(\"Failed to import attachment", self.att)
        self.assertIn("CloudAttachmentImportRegistry.shared.url(for: id)", self.att)
        self.assertIn("no bookmark or cloud credential is persisted", self.att)
        self.assertIn("tooLarge", self.att)
        self.assertIn("最大支持 104857600 字节", self.att)
        self.assertIn(".empty", self.att)

    def test_no_status_poll_or_global_icloud_mutation(self):
        # Download status is interpreted only by FileToolIO; importer itself
        # waits on coordinated access rather than polling an interim status.
        self.assertNotIn("ubiquitousItemDownloadingStatus", self.att)
        self.assertNotIn("ubiquitousItemDownloadingStatusKey", self.att)
        self.assertNotRegex(self.att, r"(?i)(icloud.{0,30}(account|setting)|account.{0,30}icloud)")

if __name__ == "__main__":
    unittest.main(verbosity=2)
