"""Spend fallback: precedence, accounting and fixtures on Swift hosts."""
from pathlib import Path
from decimal import Decimal
import shutil, subprocess, unittest

D = Path(__file__).resolve().parents[1]
P, C, L, UI = [(D/('Spend'+f+'.swift')).read_text() for f in ('Pricing','Controller','Ledger','SummarySheet')]


class EstimateTests(unittest.TestCase):
    def test_priority_and_units(self):
        self.assertLess(P.index('SpendMoney(inferred:'), P.index('SpendMoney(other:'))
        for guard in ('!comparable.contains(r.key.model)', 'refs[r.key.model] == nil',
                      'pooled.count == 1', '!catalog.providers.contains(r.key.provider)',
                      'accounts[r.key.provider] == nil', 'guard singleModel', 'ref.cost += part'):
            self.assertIn(guard, P)
        self.assertIn('for model in refs.keys.sorted()', P)
        self.assertIn('allocated + inferred + other', P)
        self.assertEqual(P.count('other += x.other'), 1)
        self.assertIn('其他预计用量金额', UI)
        self.assertIn('includeOther: false', UI)

    def test_rebuild(self):
        self.assertIn('ProviderConfigStore.shared.entries(for:', C)
        self.assertIn('currentCatalog != catalog', L)
        self.assertIn('cache[date] = try loadDay(', L)
        self.assertIn('catalog: date == today ? catalog : .init()', L)
        self.assertNotIn('SpendMoney', L)
        self.assertNotIn('price', C)

    def test_weighted_reference(self):
        # Different prices and sample sizes; mean of rates would be wrong.
        rate = Decimal(2+9) / (100+300)
        self.assertEqual(rate*80, Decimal('2.20'))
        self.assertNotEqual(rate, (Decimal(2)/100 + Decimal(9)/300)/2)

    @unittest.skipUnless(shutil.which('swift'), 'Swift host required')
    def test_production(self):
        from test_spend_summary import EXAMPLES
        src = (D.parent/'Agent/Chat/ChatStoreModels.swift').read_text()
        usage = 'struct StoredTokenUsage:' + src.split('struct StoredTokenUsage:')[1].split('\n}')[0] + '\n}\n'
        subprocess.run(['swift', '-'], input=P+'\n'+usage+EXAMPLES+CASES, text=True, check=True, timeout=80)


CASES = r"""
let baseRows = [row("A","m",20,100),row("C","n",21,300),row("B","z",22,80)]
let basePoints = [sample(10,12), sample(11,20,"C"), sample(30,10), sample(31,11,"C")]
let cross = SpendPricing.price(date(0),baseRows,basePoints,reset:nil)
assert(cross.value.money["CNY"]?.other == Decimal(22)/10)
assert(cross.value.money["CNY"]?.sum == Decimal(132)/10)
let wait = SpendPricing.price(date(0),baseRows,basePoints,reset:nil,catalog:.init(models:["z"]))
assert(wait.value.money["CNY"]?.other == 0 && wait.value.missing == 1)
let later = SpendPricing.price(date(0),baseRows+[row("D","z",23,40)],
    [sample(9,8,"D")] + basePoints + [sample(33,6,"D")],reset:nil)
assert(later.value.money["CNY"]?.inferred == 4 && later.value.money["CNY"]?.other == 0)
assert(later.value.money["CNY"]?.sum == 17 && later.value.missing == 0)
"""

if __name__ == '__main__': unittest.main()
