import importlib.util
from pathlib import Path
import unittest
P=Path(__file__).resolve().parents[1]/'local-backport-fdt-transform.py'
s=importlib.util.spec_from_file_location('fdt',P);m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
class TransformTests(unittest.TestCase):
 def test_strip_call_not_array_or_string(self):
  x=b'foo(a: 1, /* keep */); let a=[1,]; let s="f(x,)"'
  out,n=m.strip_call_commas(x)
  self.assertEqual(n,1);self.assertEqual(out,b'foo(a: 1 /* keep */); let a=[1,]; let s="f(x,)"')
 def test_declaration_and_nested_calls(self):
  out,n=m.strip_call_commas(b'func f(a: Int,) { f(a: g(a: 1,),) }')
  self.assertEqual(n,3);self.assertEqual(out,b'func f(a: Int) { f(a: g(a: 1)) }')
 def test_init_protocol_function_type_and_tuple(self):
  x=b'struct A { init(x: Int,) {} }; protocol P { func f(x: Int,) }; typealias F=(Int,)->Void; let x=(1,2,)'
  out,n=m.strip_call_commas(x);self.assertEqual(n,4);self.assertNotIn(b',)',out);self.assertIn(b'(1,2)',out)
 def test_serialized_suite_is_discovered(self):
  out=self.convert('@Suite(.serialized) struct A { @Test func f() {} }')
  self.assertIn('final class A: XCTestCase',out);self.assertNotIn('@Suite',out)
 def test_issue_is_a_real_failure(self):
  out=self.convert('struct A { @Test func f() { Issue.record("bad") } }')
  self.assertIn('XCTFail("bad")',out)
 def test_idempotent(self):
  a,n=m.strip_call_commas(b'f(a: 1,)');self.assertEqual(m.strip_call_commas(a),(a,0))
 def convert(self,s):return m.transform_tests(('import Testing\n'+s).encode())[0].decode()
 def test_native_discovery(self):
  out=self.convert('struct A { @Test func `does work`() { #expect(true) } }')
  self.assertIn('final class A: XCTestCase',out);self.assertIn('func test_does_work()',out);self.assertIn('localExpect(true)',out)
 def test_expected_error_value_not_discarded(self):
  out=self.convert('struct A { @Test func f() { #expect(throws: E.bad("reason")) { try fail() } } }')
  self.assertIn('localExpectThrows( E.bad("reason")) { try fail() }',out)
 def test_async_throws_not_sync_autoclosure(self):
  out=self.convert('struct A { @Test func f() async { await #expect(throws: (any Error).self) { try await fail() } } }')
  self.assertIn('await localExpectThrows( (any Error).self) { try await fail() }',out)
 def test_require_retains_outer_try_and_nested_call(self):
  out=self.convert('struct A { @Test func f() throws { let x = try #require(foo(#require(bar))) } }')
  self.assertIn('try localRequire(foo(localRequire(bar)))',out)
 def test_shorthand_types_are_contextual(self):
  out=self.convert('struct A { @Test(arguments: [E.one, .two]) func f(x: E) { #expect(true) } }')
  self.assertIn('as [E]',out);self.assertIn('case_f(x: case0)',out);self.assertRegex(out,r'private\s+func case_f\(x: E\)')
 def test_cartesian_not_zip(self):
  out=self.convert('struct A { @Test(arguments: [1,2], [3,4]) func f(_ x: Int, y: Int) {} }')
  self.assertEqual(out.count('for case'),2);self.assertIn('case_f(case0, y: case1)',out)
 def test_tuple_cases_not_cartesian(self):
  out=self.convert('struct A { @Test(arguments: [(1,2), (3,4)]) func f(x: Int, y: Int) {} }')
  self.assertIn('for (case0, case1)',out);self.assertIn('as [(Int, Int)]',out)
 def test_enable_becomes_real_skip(self):
  out=self.convert('struct A { @Test(.enabled(if: enabled)) func f() {} }')
  self.assertIn('func test_f() throws',out);self.assertIn('XCTSkipUnless(enabled',out)
 def test_enable_with_parameters(self):
  out=self.convert('struct A { @Test(.enabled(if: enabled), arguments: [1]) func f(_ x: Int) {} }')
  self.assertIn('XCTSkipUnless(enabled',out);self.assertIn('case_f(case0)',out)
 def test_reject_unsupported_arity(self):
  with self.assertRaises(ValueError):self.convert('struct A { @Test(arguments: [1], [2], [3]) func f(x: Int, y: Int) {} }')
 def test_already_xctest_untouched(self):
  x=b'import XCTest\nfinal class A: XCTestCase {}';self.assertEqual(m.transform_tests(x),(x,[]))
 def test_literals_and_comments_not_macro_rewritten(self):
  x=b'let x = "#expect(false)" // #require(x)\n';self.assertEqual(m.testing_macros(x)[0],x)
if __name__=='__main__':unittest.main()
