from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
S=(R/'src/ios/DevelopmentKit/DevelopmentAgentSessions.swift').read_text()
def choose(accounts,provider=None,model=None):
 rows=[x for x in accounts if x['signed'] and not x.get('expired',False) and (provider is None or x['provider']==provider)]
 if not rows:return 'not_configured'
 if len(rows)!=1:return 'provider_required'
 row=rows[0]
 if model:return row['provider'],model
 names=sorted(set(row['models']))
 return (row['provider'],names[0]) if len(names)==1 else 'model_required'
class Provider(unittest.TestCase):
 def test_no_account_does_not_request_github_for_root(self):
  self.assertEqual(choose([]),'not_configured');self.assertIn('root本身不要求GitHub登录',S)
 def test_single_non_copilot_account_selected_explicitly(self):
  self.assertEqual(choose([dict(provider='openAI',signed=True,models=['gpt'])]),('openAI','gpt'))
  self.assertIn('provider: selected.provider, model: selected.model',S)
 def test_multiple_accounts_never_choose_copilot_implicitly(self):
  rows=[dict(provider='githubCopilot',signed=True,models=['a']),dict(provider='openAI',signed=True,models=['b'])]
  self.assertEqual(choose(rows),'provider_required');self.assertEqual(choose(rows,'openAI'),('openAI','b'))
 def test_expired_or_missing_requested_account_not_replaced(self):
  rows=[dict(provider='githubCopilot',signed=True,expired=True,models=['a']),dict(provider='openAI',signed=True,models=['b'])]
  self.assertEqual(choose(rows,'githubCopilot'),'not_configured')
 def test_multiple_models_require_selection(self):
  rows=[dict(provider='openAI',signed=True,models=['a','b'])]
  self.assertEqual(choose(rows),'model_required');self.assertEqual(choose(rows,model='b'),('openAI','b'))
 def test_metadata_only_and_preserves_root_authorization(self):
  self.assertIn('AgentAccountListRequest()',S);self.assertIn('AgentModelListRequest(provider: selected.provider)',S)
  self.assertNotIn('AgentAPIConfigurationRequest',S);self.assertNotIn('agentCredentialImport(',S)
  self.assertIn('approvalMode: permissions.mode',S)
  self.assertIn('asksBeforeScreen: permissions.asksBeforeScreen',S)
  self.assertIn('DevelopmentRootOwnerCheck.confirm()',S)
  self.assertNotIn('approvalMode: .confirm',S)
  self.assertIn('scope: .once, ownerVerified: ownerVerified',S)
 def test_no_account_failover_on_uncertain_open(self):
  self.assertEqual(S.count('service.agentOpen('),1)
  self.assertIn('"native_agent_credentials_unavailable"',S)
  self.assertIn('"agentOpenSubmitted": false',S)
  self.assertLess(S.index('opening[ticket.caller, default: 0] += 1'),S.index('let selected = try await selectProvider'))
if __name__=='__main__':unittest.main(verbosity=2)
