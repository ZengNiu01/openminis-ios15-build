#!/usr/bin/env python3
"""Static source guards; not an iOS runtime or Swift typecheck."""
from pathlib import Path
import unittest

IOS = Path(__file__).resolve().parents[2]
WATCH = (IOS / "Diagnostics/BrowserResourceMonitor.swift").read_text()
CACHE = (IOS / "Agent/Chat/ChatLifecycleSupport.swift").read_text()

def block(text, start, end):
    a = text.find(start)
    if a < 0: return ""
    b = text.find(end, a + len(start))
    return text[a:b] if b >= 0 else ""

class MemoryWatchLifetimeTests(unittest.TestCase):
    def test_each_task_thread_right_is_deallocated_inside_iteration(self):
        fn = block(WATCH, "nonisolated private static func appCPUPercent()", "\n    }\n}")
        loop = block(fn, "for i in 0..<Int(threadCount) {", "\n        }\n        return total")
        release = "mach_port_deallocate(mach_task_self_, threads[i])"
        self.assertTrue(loop)
        self.assertEqual(loop.count(release), 1)
        self.assertLess(loop.find("defer {"), loop.find("thread_info("))
        self.assertEqual(fn.count("vm_deallocate("), 1)
        self.assertLess(fn.find("vm_deallocate("), fn.find("for i in 0..<Int(threadCount) {"))

    def test_weak_live_models_are_distinguished_from_cached_sessions(self):
        self.assertIn("NSHashTable<AIChatViewModel>.weakObjects()", WATCH)
        mark = block(WATCH, "    func mark(_ event: String)", "    func check(")
        self.assertIn("let vms = chats.allObjects", mark)
        self.assertIn("let cacheCount = ViewModelCache.shared.memoryCacheCount", mark)
        self.assertIn("缓存会话\\(cacheCount)", mark)
        self.assertIn("存活模型\\(vms.count)", mark)
        self.assertIn("Separate from weak live-VM sampling", CACHE)
        self.assertEqual(CACHE.count("var memoryCacheCount: Int { cache.count }"), 1)

    def test_delayed_retest_captures_post_trim_counts_without_policy_change(self):
        check = block(WATCH, "    func check(_ event: String", "    func report() -> String")
        self.assertIn("ViewModelCache.shared.trimForBudget()", check)
        self.assertIn("Task.sleep(nanoseconds: 3_000_000_000)", check)
        self.assertIn('mark("复测+3秒（回收前 \\(used) MiB）")', check)
        self.assertIn("used >= (active ? 800 : 300)", check)
        self.assertIn("used >= (active ? 640 : 260)", check)

    def test_report_labels_attempts_and_heavy_threshold_accurately(self):
        report = block(WATCH, "    func report() -> String", "\n    }\n}")
        self.assertIn("回收尝试 \\(trims) 次", report)
        self.assertIn("重清门槛 300 / 800 MiB（受冷却条件限制）", report)
        self.assertIn("缓存会话和存活模型分别统计，不代表同一对象集合", report)
        self.assertNotIn("目标 300 / 800", report)

if __name__ == "__main__":
    unittest.main(verbosity=2)
