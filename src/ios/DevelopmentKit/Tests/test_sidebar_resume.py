"""Sidebar runs and safe continuation: source contracts and production SQL."""
from pathlib import Path
import sqlite3, unittest, shutil, subprocess

IOS = Path(__file__).resolve().parents[2]
SB = IOS/'Views/ContentView/Sidebar'
ROW = (SB/'SessionRow.swift').read_text()
BG = (IOS/'Agent/Chat/AIChatViewModel+BackgroundTask.swift').read_text()


class SidebarResumeTests(unittest.TestCase):
    def test_live_only(self):
        self.assertEqual(ROW.count('Image(systemName: "globe")'), 1)
        self.assertIn('if stop?.suspendedLoop != true && work == .running {\n                Image(systemName: "globe")', ROW)
        self.assertIn('if compacting {', ROW)
        self.assertIn('failed ? "异常" : "暂停"', ROW)
        self.assertLess(ROW.index('return .waiting'), ROW.index('return .running'))
        self.assertNotIn('runningOrder', ROW.split('enum SidebarWork:', 1)[1])
        self.assertIn('SidebarActivityState.workChanges(sid)', ROW)
        self.assertIn(').share()', (SB/'SidebarGroups.swift').read_text())

    def test_outcomes(self):
        self.assertIn('currentTurnAssistantMessage()?.error', BG)
        self.assertIn('case .completed: stops.update(sid, nil)', BG)
        self.assertIn('let failed = !userDidCancel', BG)
        self.assertIn('checking[sid] == ticket', ROW)

    def test_first_and_one_action(self):
        menu = (SB/'SessionContextMenu.swift').read_text()
        self.assertLess(menu.index('SidebarResumeButton(sid:'), menu.index('actions.send(.togglePin'))
        self.assertIn('Label("恢复会话", systemImage: "play.fill")', menu)
        self.assertIn('actions.send(.resumeSession(sid, stop.token))', menu)
        self.assertEqual(ROW.count('vm.resume()'), 1)
        self.assertNotIn('retryFromMessage(', ROW)
        self.assertNotIn('sendMessage(', ROW)

    def test_races_and_locks(self):
        for s in ['available(sid)', 'resuming.insert(sid).inserted', 'stop.token == token',
                  'isCurrentlyUnlocked(sid)', 'hasPendingAsk(inSession: sid)', 'cache.get(for: sid) === vm',
                  'vm.agentHistory.last?.dbMessageId == tail.id', 'workspace.projectID(for: sid) == binding',
                  'await ChatStore.shared.sidebarResumeTail(sid) == tail, valid()',
                  'defer { resuming.remove(sid) }', '!vm.isProcessing', '!vm.isTruncatingForRetry']:
            self.assertIn(s, ROW)

    def test_sql_tail(self):
        src = (IOS/'Agent/Chat/ChatStore+Messages.swift').read_text()
        sql = src.split('func sidebarResumeTail(', 1)[1].split('"""')[1]
        c = sqlite3.connect(':memory:')
        c.execute('CREATE TABLE sessions(id, parent_session_id, remote_origin_device_id)')
        c.execute('CREATE TABLE messages(id, session_id, role, error_info, parts_json, sort_order, created_at)')
        c.executemany('INSERT INTO sessions VALUES(?,?,?)', [('s',None,None), ('c','s',None), ('r',None,'remote')])
        for s in ['s','c','r']:
            c.execute('INSERT INTO messages VALUES(?,?,?,?,?,?,?)', ('1',s,'assistant','failed','[]',1,1))
        read = lambda s: c.execute(sql,(s,)).fetchone()
        for s in ['deleted','c','r']:
            self.assertIsNone(read(s))
        self.assertEqual(read('s'), ('1',1,0))
        c.execute('INSERT INTO messages VALUES(?,?,?,?,?,?,?)', ('2','s','assistant',None,'<system-reminder>The user stopped this response. Content may be incomplete.<',2,2))
        self.assertEqual(read('s'), ('2',0,1))
        c.execute('INSERT INTO messages VALUES(?,?,?,?,?,?,?)', ('3','s','assistant',None,'The user stopped this response. Content may be incomplete.',3,3))
        self.assertEqual(read('s'), ('3',0,0))
        c.close()

    @unittest.skipUnless(shutil.which('swift'), 'Swift interpreter required')
    def test_production_resolver(self):
        swift = 'enum SidebarWork:' + ROW.split('enum SidebarWork:',1)[1].split('@MainActor static func now',1)[0] + '}\n'
        for active in (False, True):
            for waiting in (False, True):
                for parent in (False, True):
                    args = [('[' + ('"x"' if b else '') + ']') for b in (active, parent, waiting)]
                    expected = 'waiting' if waiting else ('running' if active or parent else 'idle')
                    swift += f'precondition(SidebarWork.resolve("d", active: {args[0]}, parents: {args[1]}, waiting: {args[2]}, aliases: ["d":"x"]) == .{expected})\n'
        subprocess.run(['swift','-'],input=swift,text=True,check=True)


if __name__ == '__main__':
    unittest.main()
