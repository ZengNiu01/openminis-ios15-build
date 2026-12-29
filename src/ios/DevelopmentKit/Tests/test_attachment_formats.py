#!/usr/bin/env python3
"""Synthetic-only attachment regression; compile shipped Swift on macOS."""
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

IOS = pathlib.Path(__file__).resolve().parents[2]
ROOT = IOS.parents[1]
EXPECTED = set('ips crash panic spin hang stacktrace jsonl ndjson har plist strings stringsdict entitlements xcconfig'.split())
IO = IOS / 'Agent/Chat/FileToolIO.swift'
SWIFT = r'''
import Foundation
import UniformTypeIdentifiers
var failures = 0
var checks = 0
func check(_ label: String, _ ok: Bool) {
    checks += 1
    print("\(ok ? "PASS" : "FAIL") \(label)")
    if !ok { failures += 1 }
}
func textIs(_ data: Data, _ ext: String, _ expected: String, note: Bool? = nil) -> Bool {
    guard case let .text(text, detail) = FileTextDecoder.decode(data, fileExtension: ext) else { return false }
    return text == expected && (note == nil || (detail != nil) == note!)
}
let added = "ips crash panic spin hang stacktrace jsonl ndjson har plist strings stringsdict entitlements xcconfig".split(separator: " ").map(String.init)
let raw = "{\"bug_type\":\"298\"}\n{\"processes\":[],\"sample\":\"合成样本\"}\n"
for ext in added {
    let entry = FileTypeRegistry.entry(forExtension: ext.uppercased())
    check("route and readable .\(ext)", entry?.preview == .text && entry?.modelReadable == true && entry?.deliverable == true)
    check("verbatim UTF-8 .\(ext)", textIs(Data(raw.utf8), ext, raw, note: false))
    check("picker covers extension .\(ext)", UTType(filenameExtension: ext).map { FileTypeRegistry.pickerContentTypes.contains($0) } ?? false)
}
check("empty text", textIs(Data(), "ips", ""))
check("invalid JSON remains text", textIs(Data("not JSON {\n".utf8), "ips", "not JSON {\n"))
check("JSONL remains multiline", textIs(Data("{}\n[]\n".utf8), "jsonl", "{}\n[]\n"))
check("XML remains verbatim", textIs(Data("<?xml version=\"1.0\"?>\n".utf8), "plist", "<?xml version=\"1.0\"?>\n"))
let unicode = "标题 = 中文 😀\nsecond line\n"
let encodings: [([UInt8], String.Encoding, String)] = [
    ([0xff, 0xfe], .utf16LittleEndian, "UTF16LE"),
    ([0xfe, 0xff], .utf16BigEndian, "UTF16BE"),
    ([0xff, 0xfe, 0x00, 0x00], .utf32LittleEndian, "UTF32LE"),
    ([0x00, 0x00, 0xfe, 0xff], .utf32BigEndian, "UTF32BE"),
    ([0xef, 0xbb, 0xbf], .utf8, "UTF8BOM"),
]
for (bom, encoding, label) in encodings {
    let data = Data(bom) + unicode.data(using: encoding)!
    check(label + " Chinese and emoji", textIs(data, "strings", unicode, note: true))
}
let ascii = "\"hello\" = \"world\";\n"
check("strings UTF16LE without BOM", textIs(ascii.data(using: .utf16LittleEndian)!, "strings", ascii, note: true))
check("strings UTF16BE without BOM", textIs(ascii.data(using: .utf16BigEndian)!, "strings", ascii, note: true))
check("unknown binary not guessed UTF16", FileTextDecoder.decode(ascii.data(using: .utf16LittleEndian)!, fileExtension: "bin") == .binary)
check("ordinary binary", FileTextDecoder.decode(Data([0x89, 0x50, 0x4e, 0x47, 0]), fileExtension: "ips") == .binary)
check("NUL beyond old 512-byte probe", FileTextDecoder.decode(Data(repeating: 65, count: 1024) + Data([0]), fileExtension: "log") == .binary)
check("invalid UTF8", FileTextDecoder.decode(Data([0xff, 0x81]), fileExtension: "ips") == .invalidEncoding)
check("malformed UTF16 BOM", FileTextDecoder.decode(Data([0xff, 0xfe, 0x61]), fileExtension: "strings") == .invalidEncoding)
check("malformed UTF32 BOM", FileTextDecoder.decode(Data([0, 0, 0xfe, 0xff, 0x61]), fileExtension: "strings") == .invalidEncoding)
let value: [String: Any] = ["message": "合成测试", "enabled": true, "items": [1, 2, 3]]
let binary = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
for ext in ["plist", "strings", "stringsdict", "entitlements", "PLIST"] {
    var roundtrip = false
    if case let .text(xml, note) = FileTextDecoder.decode(binary, fileExtension: ext),
       let data = xml.data(using: .utf8),
       let decoded = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? NSDictionary {
        roundtrip = decoded == value as NSDictionary && note?.contains("Original file unchanged") == true
    }
    check("binary property-list roundtrip .\(ext)", roundtrip)
}
check("bplist not misread under another extension", FileTextDecoder.decode(binary, fileExtension: "ips") == .binary)
check("corrupt bplist reports decode error", FileTextDecoder.decode(Data("bplist00broken".utf8), fileExtension: "plist") == .invalidPropertyList)
let scalar = try PropertyListSerialization.data(fromPropertyList: "text", format: .binary, options: 0)
if case .text(_, note: .some(_)) = FileTextDecoder.decode(scalar, fileExtension: "plist") {
    check("valid binary string root", true)
} else { check("valid binary string root", false) }
check("input size cap", FileTextDecoder.decode(Data(count: FileTextDecoder.maxBytes + 1), fileExtension: "ips") == .tooLarge)
check("binary-plist size cap", FileTextDecoder.decode(Data("bplist00".utf8) + Data(count: FileTextDecoder.maxPropertyListBytes), fileExtension: "plist") == .tooLarge)
let repeated = try PropertyListSerialization.data(fromPropertyList: Array(repeating: String(repeating: "x", count: 4096), count: 2000), format: .binary, options: 0)
check("expanded property list cap", FileTextDecoder.decode(repeated, fileExtension: "plist") == .tooLarge)
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("minis-attachments-" + UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
let original = directory.appendingPathComponent("sample.plist")
try binary.write(to: original)
let doc = try FileToolIO.readTextDocument(original, cancellation: .init())
check("document byte count is original", doc.byteCount == binary.count)
check("binary original byte-for-byte unchanged", try Data(contentsOf: original) == binary)
if case .text(_, note: .some(_)) = doc.content { check("document uses decoder", true) } else { check("document uses decoder", false) }
let big = directory.appendingPathComponent("large.ips")
try Data(repeating: 65, count: FileTextDecoder.maxBytes + 1).write(to: big)
let large = try FileToolIO.readTextDocument(big, cancellation: .init())
check("bounded file read refuses oversize", large.content == .tooLarge && large.byteCount == FileTextDecoder.maxBytes + 1)
let picker = FileTypeRegistry.pickerContentTypes.map(\.identifier)
check("picker deduplicated", Set(picker).count == picker.count)
check("legacy text types retained", ["log", "json", "xml", "yaml", "yml", "toml", "ini", "conf", "cfg", "swift"].allSatisfy { FileTypeRegistry.entry(forExtension: $0)?.preview == .text })
check("PDF route unchanged", FileTypeRegistry.entry(forExtension: "pdf")?.preview == .quickLook)
check("binary bundles not advertised as text", ["dmp", "logarchive", "trace"].allSatisfy { FileTypeRegistry.entry(forExtension: $0) == nil })
print("SWIFT_CHECKS \(checks) checked; \(failures) failed")
exit(failures == 0 ? 0 : 1)
'''


class AttachmentFormatTests(unittest.TestCase):
    def test_registry_and_picker(self):
        source = IO.read_text()
        rows = re.findall(r'FileTypeEntry\(extensions: \[(.*?)\],\s*utType:(.*?)(?=\n\s*FileTypeEntry|\n\s*\])', source, re.S)
        text_exts = set()
        for exts, rest in rows:
            if 'preview: .text' in rest and 'modelReadable: true' in rest:
                text_exts.update(re.findall(r'"([a-z0-9]+)"', exts))
        self.assertTrue(EXPECTED <= text_exts, EXPECTED - text_exts)
        picker = source.split('static var pickerContentTypes:', 1)[1].split('static var modelReadableExtensions:', 1)[0]
        self.assertIn('for ext in entry.extensions', picker)
        self.assertIn('UTType.types(tag: ext', picker)
        self.assertIn('seen.insert(type.identifier)', picker)
        self.assertNotIn('out.append(.data)', picker)

    def test_import_declarations_are_alternate_viewers(self):
        info = plistlib.loads((IOS / 'Info.plist').read_bytes())
        imported = info['UTImportedTypeDeclarations']
        mapped = {d['UTTypeTagSpecification']['public.filename-extension'][0]: d for d in imported}
        self.assertEqual(set(mapped), EXPECTED)
        ids = {d['UTTypeIdentifier'] for d in imported}
        self.assertEqual(len(ids), len(EXPECTED))
        viewer = next(d for d in info['CFBundleDocumentTypes'] if set(d['LSItemContentTypes']) == ids)
        self.assertEqual(viewer['CFBundleTypeRole'], 'Viewer')
        self.assertEqual(viewer['LSHandlerRank'], 'Alternate')
        self.assertTrue(all(d['UTTypeIdentifier'] not in ids for d in info.get('UTExportedTypeDeclarations', [])))
        for ext, row in mapped.items():
            parent = 'public.data' if ext in {'plist', 'strings', 'stringsdict', 'entitlements'} else 'public.plain-text'
            self.assertEqual(row['UTTypeConformsTo'], [parent])
        self.assertIn('com.zengniu.minis.app.minisbak', {d['UTTypeIdentifier'] for d in info['UTExportedTypeDeclarations']})

    def test_read_and_preview_share_bounded_decoder(self):
        tools = (IOS / 'Agent/Chat/AIChatViewModel+FileTools.swift').read_text()
        read = tools.split('func executeFileRead(', 1)[1].split('func executeFileWrite(', 1)[0]
        preview = (IOS / 'Views/Chat/MinisMediaViews.swift').read_text().split('struct MinisTextPreviewView:', 1)[1].split('// MARK: - UITextView', 1)[0]
        for section in [read, preview]:
            self.assertIn('FileToolIO.run(', section)
            self.assertIn('FileToolIO.readTextDocument(', section)
            self.assertNotIn('Data(contentsOf:', section)
            self.assertNotIn('encoding: .ascii', section)
            self.assertIn('case .tooLarge:', section)
        self.assertIn('next_offset=', read)
        self.assertIn('kMaxFileReadChars = 80_000', read)
        self.assertIn('let limit = 200_000', preview)
        self.assertIn('Preview truncated at', preview)
        source = IO.read_text()
        bounded = source.split('static func readTextDocument(', 1)[1].split('/// file_write:', 1)[0]
        self.assertIn('handle.read(upToCount: count)', bounded)
        self.assertIn('coordinatedRead(url', bounded)
        self.assertIn('isCloudBacked(url)', bounded)
        self.assertIn('cancellation.isCancelled', bounded)

    def test_decoder_does_not_parse_diagnostic_json_or_write_original(self):
        decoder = IO.read_text().split('enum FileTextDecoder {', 1)[1].split('/// [T-filetool-io-offmain]', 1)[0]
        self.assertNotIn('JSONSerialization', decoder)
        self.assertNotIn('.write(', decoder)
        self.assertNotIn('URLSession', decoder)
        self.assertIn('fitsPropertyListBudget', decoder)
        self.assertIn('depth <= 64', decoder)
        self.assertIn('maxPropertyListBytes', decoder)
        self.assertIn('Original file unchanged', decoder)
        self.assertIn('file_edit cannot edit the binary original', decoder)

    def test_existing_import_paths_remain_in_use(self):
        picker = (IOS / 'Views/Chat/AIChatView/AIChatView.swift').read_text()
        self.assertIn('contentTypes: FileTypeRegistry.pickerContentTypes', picker)
        importer = (IOS / 'Shared/ExternalFileImporter.swift').read_text()
        self.assertIn('copyItem', importer)
        self.assertIn('attachment', importer)
        links = (IOS / 'Views/Chat/AIChatView/AIChatView+LinkAndDrop.swift').read_text()
        self.assertIn('FileTypeRegistry.entry(forExtension: ext)', links)

    def test_share_wakeup_and_developer_documents(self):
        info = plistlib.loads((IOS / 'Info.plist').read_bytes())
        schemes = {s for row in info['CFBundleURLTypes'] for s in row['CFBundleURLSchemes']}
        extension = (IOS / 'ShareExtension/ShareViewController.swift').read_text()
        self.assertIn('URL(string: "zengniu-minis://share")', extension)
        self.assertNotIn('URL(string: "minis://share")', extension)
        self.assertIn('zengniu-minis', schemes)
        share = (IOS / 'ShareExtension/ShareViewModel.swift').read_text()
        listed = set(re.findall(r'"([a-z0-9]+)"', share.split('developerDocumentExtensions: Set<String> = [', 1)[1].split(']', 1)[0]))
        self.assertEqual(listed, EXPECTED)
        self.assertLess(share.index('processDeveloperDocument(provider)'), share.index('processText(provider)'))

    def test_async_import_keeps_shared_source_until_cache_or_cancel(self):
        store = (IOS / 'Shared/SharedContainerStore.swift').read_text()
        view_model = (IOS / 'Agent/Chat/AIChatViewModel+Attachments.swift').read_text()
        self.assertIn('importingFiles[file.standardizedFileURL.path] == nil', store)
        self.assertIn('!pendingNames.contains(file.lastPathComponent)', store)
        remember = view_model.split('func remember(', 1)[1].split('func url(for', 1)[0]
        self.assertIn('SharedContainerStore.retainForImport(url, owner: id)', remember)
        self.assertIn('SharedContainerStore.releaseAfterImport(url, owner: id)', view_model)
        ready = 'cachePickedFile' + view_model.split('self.cachePickedFile(data:', 1)[1].split('} catch is CancellationError', 1)[0]
        self.assertIn('?.loadState == .ready', ready)
        self.assertLess(ready.index('cachePickedFile'), ready.index('forgetURL'))
        self.assertIn('guard let self else {', view_model)
        self.assertIn('CloudAttachmentImportRegistry.shared.forgetURL(id)', view_model)

    def test_version_and_workflow_scope(self):
        workflow = (ROOT / '.github/workflows/build.yml').read_text()
        other = (ROOT / '.github/workflows/cloud-round7.yml').read_text()
        # Check the first opt-in release without pinning every subsequent patch.
        patches = re.findall(r'(?m)^      CLOUD_PACKAGE_VERSION: "1\.15\.([0-9]+)"$', workflow)
        self.assertEqual(len(patches), 1)
        self.assertGreaterEqual(int(patches[0]), 97)
        branch = 'fix/minis-attachments-1.15.94'
        branches = re.search(r'(?m)^  push:\n    branches: \[([^\n]+)\]$', workflow)
        self.assertIsNotNone(branches)
        self.assertIn(branch, [item.strip() for item in branches[1].split(',')])
        # Only marked pushes on this branch can run the build job.
        gate = ("github.event_name != 'push' || "
                f"github.ref != 'refs/heads/{branch}' || "
                "contains(github.event.head_commit.message, '[build-deb]')")
        header = workflow.split('\n  build:\n', 1)[1].split('    steps:', 1)[0]
        self.assertEqual(re.findall(r'(?m)^    if: (.+)$', header), [gate])
        self.assertIn('workflow_dispatch:', workflow)
        self.assertIn('runs-on: macos-15\n', workflow)
        self.assertIn('test_attachment_formats.py', workflow)
        self.assertIn('branches-ignore: [fix/minis-webkit-1.15.93, fix/minis-attachments-1.15.94]', other)

    @unittest.skipUnless(sys.platform == 'darwin' and shutil.which('xcrun'), 'requires Apple Foundation/UTType and Swift compiler on the macOS build runner')
    def test_shipped_swift_decoder(self):
        with tempfile.TemporaryDirectory(prefix='minis-attachment-tests-') as temp:
            folder = pathlib.Path(temp)
            main = folder / 'main.swift'
            main.write_text(SWIFT)
            binary = folder / 'attachment-tests'
            compile_result = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(IO), str(main), '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(compile_result.returncode, 0, compile_result.stdout + compile_result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
            print(result.stdout, flush=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertRegex(result.stdout, r'SWIFT_CHECKS [0-9]+ checked; 0 failed')


if __name__ == '__main__':
    unittest.main(verbosity=2)
