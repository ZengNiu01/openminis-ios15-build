"""Post-review source contracts and transaction-state models; no Swift/device run."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
A=R/'DevKit/Apelin/Apelind/Session'
D=R/'src/ios/DevelopmentKit'
class ReviewFixes(unittest.TestCase):
 def test_root_identity_and_child_path(self):
  s=(A/'Agent/AgentRunCode.swift').read_text()
  self.assertIn('getuid() == 0 && geteuid() == 0',s)
  env=s.split('static func environment(',1)[1].split('private static func offThePool',1)[0]
  self.assertLess(env.index('if asRoot {'),env.index('DevelopmentEnvironment.prepared'))
  self.assertIn('return common + ["PATH=',env)
 def test_respring_transaction_is_stable_across_retry(self):
  s=(A/'Install/InstallBridge.swift').read_text().split('func respring()',1)[1].split('// MARK:',1)[0]
  self.assertLess(s.index('let transaction = UUID()'),s.index('withServiceGrace'))
  self.assertIn('respring(transaction: transaction)',s)
 def test_intent_is_persisted_before_remote_submit(self):
  s=(A/'Install/InstallBridge.swift').read_text().split('private func runInstall(',1)[1].split('/// Whether the package database',1)[0]
  self.assertLess(s.index('$0.status = .submitted'),s.index('self.service.submitInstall'))
  self.assertIn('observedAmbiguousSubmission',s);self.assertIn('"do_not_retry": .bool(true)',s)
 def test_ambiguous_then_refusal_stays_unknown(self):
  for attempts,expected in [([True],True),([False],False),([False,True],False),([True,False],False)]:
   ambiguous=False;rejected=False
   for known in attempts:
    if not known:ambiguous=True
    rejected=known and not ambiguous
   self.assertEqual(rejected,expected)
 def test_unresolved_install_is_not_replaced(self):
  s=(A/'Install/ManagedPackagePolicy.swift').read_text()
  self.assertIn('$0.status == .submitted || $0.status == .removing',s)
  s=(A/'Install/InstallBridge.swift').read_text()
  self.assertIn('record.status == .submitted || record.status == .removing',s)
 def test_cancel_and_manual_terminal_fence(self):
  s=(D/'MinisDevBridge.swift').read_text();self.assertEqual(s.count('try Task.checkCancellation()'),3)
  s=(D/'DevelopmentApprovalGate.swift').read_text();self.assertIn('withTaskCancellationHandler',s)
  s=(D/'DevelopmentRuntime.swift').read_text();self.assertIn('if ticket.cli && ["ptyOpen"',s);self.assertIn('terminal_manual_only',s)
if __name__=='__main__':unittest.main(verbosity=2)
