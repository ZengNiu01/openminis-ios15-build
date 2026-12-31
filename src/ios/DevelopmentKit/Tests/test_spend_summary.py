#!/usr/bin/env python3
"""Offline checks only. No account requests or app databases."""
import sqlite3, re, unittest, os, tempfile, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
P = (ROOT / 'SpendPricing.swift').read_text()
S = (ROOT / 'SpendLedger.swift').read_text()
C = (ROOT / 'SpendController.swift').read_text()
UI = (ROOT / 'SpendSummarySheet.swift').read_text()

class SpendTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript(S.split('try d.exec("""')[1].split('"""')[0])
        self.insert = re.search(r'INSERT OR IGNORE INTO usage VALUES\([^)]*\)', S).group()
        self.sample = re.search(r'INSERT OR IGNORE INTO balances VALUES\([^)]*\)', S).group()

    def test_menu(self):
        folder = ROOT.parent / 'Views/Chat/AIChatView'
        t = (folder / 'Toolbar/ChatToolbarHost.swift').read_text()
        labels = re.findall('UIAction\\(title: "([^"]+)"', t)
        n = labels.index('项目重命名')
        self.assertEqual(labels[n:n+5], ['项目重命名','构建分发','Git 仓库','今日余额用量汇总','用户发送指令汇总'])
        self.assertIn('if route == "spend" { showSpendSummary = true; return }', (folder/'AIChatView+TrailingMenu.swift').read_text())
        self.assertIn('$showSpendSummary) { SpendSummarySheet()', (folder / 'AIChatView.swift').read_text())

    def test_replay_and_account_identity(self):
        data = [('a',1,'p1','m','A',11,22,33,44),('b',1,'p2','m','A',4,3,2,1)]
        self.db.executemany(self.insert, data * 3)
        self.assertEqual(self.db.execute('SELECT p,SUM(i+o+r+w) FROM usage GROUP BY p ORDER BY p').fetchall(), [('p1',110),('p2',10)])
        self.db.executemany(self.sample, [('pool',4,'{}')]*10)
        self.assertEqual(self.db.execute('SELECT count(*) FROM balances').fetchone()[0], 1)

    def test_half_open_dates_and_counter(self):
        self.db.executemany(self.insert, [(str(i),i,'p','m','A',1,0,0,0) for i in [1,90,91,100]])
        before = self.db.execute('SELECT * FROM usage').fetchall()
        reset = re.search(r'UPDATE meta SET previous=start,start=.*?,undo=1', S).group()
        undo = re.search(r'UPDATE meta SET start=previous,previous=NULL,undo=0 WHERE undo=1', S).group()
        for t in [90,91]: self.db.execute(re.sub(r'start=\\\([^)]+\)', 'start='+str(t), reset))
        self.assertEqual(self.db.execute('SELECT count(*) FROM usage,meta WHERE t>=start AND t<100').fetchone()[0],1)
        self.db.execute(undo)
        self.assertEqual(self.db.execute('SELECT start,undo FROM meta').fetchone(),(90,0))
        self.assertEqual(before,self.db.execute('SELECT * FROM usage').fetchall())

    def test_paged_orphans(self):
        self.db.executescript('CREATE TABLE messages(id,created_at,provider_instance_id,model_id,model_display_name,provider_type,token_usage,session_id); CREATE TABLE sessions(id,model_id);')
        self.db.executemany('INSERT INTO messages VALUES(?,0,NULL,NULL,NULL,NULL,1,?)', [(i,i) for i in range(1921)])
        statement = S.split('try src.query("""')[1].split('"""')[0].replace(r'\(upper)','1921').replace(r'\(cursor)','?')
        cursor=0; result=[]
        while True:
            rows = self.db.execute(statement,(cursor,)).fetchall()
            if not rows: break
            self.assertLessEqual(len(rows),192); result.extend(row[1] for row in rows); cursor=rows[-1][0]
        self.assertEqual(result,list(range(1921)))

    def test_no_refresh_on_open(self):
        self.assertNotIn('fetchUsageStats(', S+C+UI)
        self.assertNotIn('parts_json', S)
        self.assertNotIn('QuotaStore.shared.refresh(', C.split('func refresh(id:')[0])
        self.assertEqual(C.count('await QuotaStore.shared.refresh('),1)
        self.assertIn('pools.insert(key).inserted',C)
        self.assertIn('for (i, a) in queue.enumerated()',C)
        self.assertIn('actor SpendLedger', S)
        self.assertNotIn('AIChatViewModel', UI)

    @unittest.skipUnless(os.environ.get('MINIS_SPEND_SWIFT_TESTS')=='1','opt in on a Swift host')
    def test_real_swift_pricing(self):
        models = (ROOT.parent/'Agent/Chat/ChatStoreModels.swift').read_text()
        usage = 'struct StoredTokenUsage:' + models.split('struct StoredTokenUsage:')[1].split('\n}')[0] + '\n}\n'
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/'test.swift'
            path.write_text(P+'\n'+usage+EXAMPLES)
            subprocess.run(['swift',str(path)],check=True,timeout=60)

EXAMPLES = r'''
func date(_ x: Int) -> Date { Date(timeIntervalSince1970: Double(x)) }
func sample(_ at: Int, _ amount: Decimal, _ group: String = "A", _ currency: String = "CNY") -> SpendPoint {
    SpendPoint(pool: group, members: [group], currency: currency, at: date(at), amount: amount, cap: nil, used: nil, expiry: nil)
}
func row(_ account: String, _ model: String, _ at: Int, _ tokens: Int) -> SpendPricing.Record {
    .init(at: date(at), key: SpendKey(provider: account, model: model), name: model,
          tokens: SpendTokens(input: tokens, count: 1))
}
let rows = [row("A","m",20,30),row("A","m",21,70),row("B","m",22,50),row("B","other",24,40)]
let points = [sample(10,17), sample(30,15)]
let day = SpendPricing.price(date(0),rows,points,reset:date(21))
assert(day.value.money["CNY"]?.allocated == 2)
assert(day.value.money["CNY"]?.inferred == 1)
assert(day.value.money["CNY"]?.other == Decimal(8)/10)
assert(day.value.missing == 0 && day.value.tokens.total == 190)
assert(SpendValue.sum(day.lines.values.map(\.since)).money["CNY"]?.sum == Decimal(32)/10)
let topUp = SpendPricing.price(date(0),rows,[sample(10,12),sample(30,15)],reset:nil)
assert(topUp.value.money.isEmpty && topUp.adjustments == 1)
let mixed = SpendPricing.price(date(0),rows+[row("C","m",25,80)],
 [sample(10,17),sample(11,20,"C","USD"),sample(30,15),sample(31,19,"C","USD")],reset:nil)
assert(mixed.value.money.count == 2 && mixed.value.missing == 2)
'''

if __name__ == '__main__': unittest.main()
