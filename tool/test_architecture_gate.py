"""Architecture gate regression tests, including real scanner fixtures."""
import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from architecture_gate import (
    THRESHOLDS, SCOPE, Incomparable, compare, cycle_edges, hard_layer, validate,
)
from architecture_health import module

ROOT = Path(__file__).resolve().parents[1]


def edge(a, b, line=1, conditional=False, kind='import'):
    return dict(source=a, target=b, line=line, conditional=conditional, kind=kind)


def candidate(rule, file, target, line=1):
    return dict(rule=rule, file=file, target=target, line=line, conditional=False)


def method(file='lib/a.dart', name='run', score=1, span=10, line=1):
    return dict(file=file, name=name, **{'class': 'A'}, complexity=score,
                span=span, line=line, end=line+span-1, token_count=100)


def snapshot(edges=(), layers=(), methods=(), classes=(), clones=(), shapes=(), fragments=()):
    from collections import Counter
    s = dict(schema=1, head='a'*40, branch='main', source_sha256='b'*64,
             scope=SCOPE, thresholds=copy.deepcopy(THRESHOLDS), parse_errors=[],
             unresolved_local_imports=[], working_tree_source_changes=[],
             internal_edges=list(edges), layer_candidates=list(layers),
             classes=list(classes), methods=list(methods), modules=[],
             exact_clones=list(clones), structural_clone_groups=list(shapes),
             normalized_fragments=list(fragments))
    groups, cyclic = cycle_edges(s)
    s['cycles'] = [dict(files=g, edges=[e for e in cyclic.values()
                       if e['source'] in g and e['target'] in g]) for g in groups]
    cross = Counter((module(e['source']), module(e['target'])) for e in edges
                    if module(e['source']) != module(e['target']))
    s['module_edges'] = [dict(source=a,target=b,count=n) for (a,b),n in sorted(cross.items())]
    s['counts'] = dict(files=max(1, len({e[k] for e in edges for k in ('source','target')})),
                       internal_directives=len(edges), unique_edges=len({(e['source'],e['target']) for e in edges}),
                       scc=len(groups), layer_candidates=len(layers), classes=len(classes),
                       methods=len(methods), clone_pairs=len(clones), shape_groups=len(shapes),
                       normalized_fragment_pairs=len(fragments))
    return s


class ComparatorTest(unittest.TestCase):
    def test_existing_debt_and_shifted_lines_do_not_block(self):
        a,b='lib/a.dart','lib/b.dart'
        old=snapshot([edge(a,b),edge(b,a)], [candidate('core_to_feature','lib/core/a.dart','lib/features/a.dart')])
        new=copy.deepcopy(old)
        for e in new['internal_edges']: e['line']+=20
        for c in new['layer_candidates']: c['line']+=10
        d=compare(validate(old,'old'),validate(new,'new'))
        self.assertEqual(d['blockers'],[])
        self.assertEqual(d['warnings'],[])

    def test_cycle_count_unchanged_but_new_cycle_blocks(self):
        a,b,c,d=map(lambda x:f'lib/{x}.dart','abcd')
        old=snapshot([edge(a,b),edge(b,a),edge(c,d)])
        new=snapshot([edge(a,b),edge(c,d),edge(d,c)])
        result=compare(old,new)
        self.assertEqual(old['counts']['scc'],new['counts']['scc'])
        self.assertEqual({(x['edge']['source'],x['edge']['target']) for x in result['blockers']},
                         {(c,d),(d,c)})
        self.assertEqual(len([x for x in result['removed'] if x['code']=='REMOVED_CYCLIC_EDGE']),2)

    def test_expand_existing_scc_and_internal_edge(self):
        a,b,c=map(lambda x:f'lib/{x}.dart','abc')
        old=snapshot([edge(a,b),edge(b,a),edge(b,c)])
        expanded=snapshot([*old['internal_edges'],edge(c,a,conditional=True)])
        result=compare(old,expanded)
        self.assertEqual(len(result['blockers']),2)
        added=snapshot([*expanded['internal_edges'],edge(a,c)])
        self.assertEqual(len(compare(expanded,added)['blockers']),1)

    def test_self_loop_and_conditional_export_block(self):
        a='lib/a.dart'
        d=compare(snapshot(),snapshot([edge(a,a,conditional=True,kind='export')]))
        self.assertEqual(d['blockers'][0]['code'],'NEW_CYCLIC_EDGE')

    def test_confirmed_import_rules(self):
        checks=[
            candidate('core_to_feature','lib/core/a.dart','lib/features/a.dart'),
            candidate('domain_platform_ui_sdk','lib/features/x/domain/a.dart','package:flutter/material.dart'),
            candidate('view_infrastructure_sdk','lib/features/x/widgets/a.dart','package:drift/drift.dart'),
            candidate('repository_dependency_same_feature','lib/features/x/data/sqlite_a_repository.dart','lib/features/x/data/sqlite_b_repository.dart'),
            candidate('domain_outward_layer','lib/features/x/domain/a.dart','lib/features/x/data/sqlite_b_repository.dart'),
            candidate('domain_outward_layer','lib/features/x/domain/a.dart','lib/features/x/widgets/detail_page.dart'),
            candidate('view_infrastructure_import','lib/features/x/widgets/a.dart','lib/core/db/local_database.dart'),
        ]
        self.assertTrue(all(hard_layer(c) for c in checks))
        result=compare(snapshot(),snapshot(layers=checks))
        self.assertEqual(len(result['blockers']),len(checks))

    def test_interface_clipboard_and_composition_root_warn(self):
        checks=[
            candidate('repository_dependency_same_feature','lib/features/x/data/sqlite_a_repository.dart','lib/features/x/a_repository.dart'),
            candidate('view_infrastructure_sdk','lib/features/x/widgets/a.dart','package:flutter/services.dart'),
            candidate('view_infrastructure_sdk','lib/main_native.dart','package:drift/drift.dart'),
            candidate('view_infrastructure_import','lib/features/x/widgets/a.dart','lib/core/db/account_database_providers.dart'),
        ]
        result=compare(snapshot(),snapshot(layers=checks))
        self.assertEqual(result['blockers'],[])
        self.assertEqual(len(result['warnings']),4)

    def test_same_layer_total_different_identity_blocks(self):
        a=candidate('core_to_feature','lib/core/a.dart','lib/features/a.dart')
        b=candidate('core_to_feature','lib/core/a.dart','lib/features/b.dart')
        self.assertEqual(len(compare(snapshot(layers=[a]),snapshot(layers=[b]))['blockers']),1)

    def test_method_complexity_growth_below_threshold_warns(self):
        old=snapshot(methods=[method(score=2)])
        new=snapshot(methods=[method(score=3,line=9)])
        d=compare(old,new)
        self.assertEqual(d['blockers'],[])
        self.assertEqual(d['warnings'][0]['code'],'METHOD_GROWTH')
        self.assertEqual(d['warnings'][0]['changes']['complexity']['after'],3)

    def test_new_large_class_and_method_warn(self):
        c=dict(file='lib/a.dart',name='Large',span=301,methods=26,max_complexity=20,line=1)
        d=compare(snapshot(),snapshot(classes=[c],methods=[method(score=15,span=80)]))
        self.assertEqual({x['code'] for x in d['warnings']},{'CLASS_GROWTH','METHOD_GROWTH'})
        self.assertEqual(d['blockers'],[])

    def test_ambiguous_symbols_not_overwritten(self):
        a,b=method(score=2,line=1),method(score=4,line=20)
        old=snapshot(methods=[a,b])
        self.assertEqual(compare(old,snapshot(methods=[dict(b,line=50),dict(a,line=70)]))['warnings'],[])
        d=compare(old,snapshot(methods=[a,dict(b,complexity=5)]))
        self.assertEqual(d['warnings'][0]['code'],'AMBIGUOUS_SYMBOL_REVIEW')

    def test_clone_and_coupling_growth_warn(self):
        a,b=method(),method(file='lib/b.dart')
        old=snapshot()
        new=snapshot([edge('lib/features/a/a.dart','lib/features/b/b.dart')],
                     clones=[dict(a=a,b=b,exact_shared_tokens=70)],
                     shapes=[[a,b]],fragments=[dict(a=a,b=b,normalized_shared_tokens=100)])
        d=compare(old,new)
        self.assertEqual(d['blockers'],[])
        self.assertEqual(len([x for x in d['warnings'] if x['code']=='CLONE_REVIEW']),3)
        self.assertIn('COUPLING_GROWTH',{x['code'] for x in d['warnings']})

    def test_invalid_snapshots_fail_closed(self):
        for change in [
            {'schema':2}, {'thresholds':{}}, {'scope':'other'},
            {'parse_errors':[{'file':'lib/a.dart'}]},
            {'unresolved_local_imports':[{'file':'lib/a.dart'}]},
            {'source_sha256':'bad'}, {'counts':{'files':0}},
            {'cycles':[{'files':['lib/a.dart'],'edges':[]}]},
        ]:
            with self.subTest(change=change), self.assertRaises(Incomparable):
                validate(dict(snapshot(),**change),'fixture')

    def test_corrupt_cycle_inventory_fails_closed(self):
        old=snapshot([edge('lib/a.dart','lib/b.dart'),edge('lib/b.dart','lib/a.dart')])
        old['cycles']=[]
        old['counts']['scc']=0
        with self.assertRaises(Incomparable): validate(old,'fixture')


class CliTest(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base=Path(self.tmp.name)

    def write(self,name,data):
        p=self.base/name
        p.write_text(json.dumps(data))
        return p

    def call_gate(self,before,after,*extra,offline=True):
        cmd=[sys.executable,'-B',str(ROOT/'tool/architecture_gate.py'),
             '--before',str(before),'--after',str(after),'--history',str(before),'--json']
        if offline: cmd.append('--offline')
        return subprocess.run([*cmd,*extra],cwd=ROOT,capture_output=True,text=True)

    def test_cli_exit_status_and_history_not_overwritten(self):
        before=self.write('before.json',snapshot())
        after=self.write('after.json',snapshot([edge('lib/a.dart','lib/a.dart')]))
        old=before.read_bytes()
        r=self.call_gate(before,after)
        self.assertEqual(r.returncode,1,r.stderr)
        self.assertEqual(json.loads(r.stdout)['status'],'FAIL')
        r=self.call_gate(before,before)
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertEqual(json.loads(r.stdout)['status'],'PASS')
        r=self.call_gate(before,before,'--json-output',str(before))
        self.assertEqual(r.returncode,2)
        self.assertEqual(before.read_bytes(),old)

    def test_cli_blocked_stale_and_bad_json(self):
        before=self.write('before.json',snapshot())
        r=self.call_gate(before,before,offline=False)
        self.assertEqual(r.returncode,2)
        self.assertIn('current source/HEAD',json.loads(r.stdout)['error'])
        bad=self.base/'bad.json'
        bad.write_text('{bad')
        r=self.call_gate(before,bad)
        self.assertEqual(r.returncode,2)
        self.assertEqual(json.loads(r.stdout)['status'],'BLOCKED')

    def test_cli_warning_exit_zero(self):
        before=self.write('before.json',snapshot(methods=[method(score=2)]))
        after=self.write('after.json',snapshot(methods=[method(score=3)]))
        r=self.call_gate(before,after)
        self.assertEqual(r.returncode,0)
        self.assertEqual(json.loads(r.stdout)['status'],'PASS_WITH_WARNINGS')


class RealScannerTest(unittest.TestCase):
    @unittest.skipUnless((ROOT / '.dart_tool/package_config.json').is_file(),
                         'Dart package config not installed')
    def test_real_dart_scan_gate(self):
        import shutil
        from urllib.parse import urljoin
        self.assertIsNotNone(shutil.which('dart'), 'Dart SDK required')
        with tempfile.TemporaryDirectory(prefix='elp-arch-gate-fixture-') as tmp:
            repo=Path(tmp)
            (repo/'tool').mkdir()
            (repo/'.dart_tool').mkdir()
            for f in ('architecture_health.py','architecture_health_ast.dart','architecture_gate.py'):
                shutil.copy2(ROOT/'tool'/f,repo/'tool'/f)
            config=ROOT/'.dart_tool/package_config.json'
            obj=json.loads(config.read_text())
            for package in obj['packages']:
                package['rootUri']=urljoin(config.as_uri(),package['rootUri'])
            (repo/'.dart_tool/package_config.json').write_text(json.dumps(obj))
            def put(path,content):
                f=repo/path
                f.parent.mkdir(parents=True,exist_ok=True)
                f.write_text(content)
            def invoke(*args):
                return subprocess.run(args,cwd=repo,capture_output=True,text=True,
                                      env={**os.environ,'PYTHONDONTWRITEBYTECODE':'1'})
            def ok(*args):
                result=invoke(*args)
                self.assertEqual(result.returncode,0,result.stdout+'\n'+result.stderr)
                return result
            ok('git','init','-q')
            ok('git','-c','user.name=Architecture Fixture','-c','user.email=fixture@example.invalid',
               '-c','core.hooksPath=/dev/null','-c','commit.gpgsign=false',
               'commit','--allow-empty','-qm','test: 建立隔離架構測試基準')
            put('lib/core/demo/a.dart',"import 'b.dart';\nclass A {}\n")
            put('lib/core/demo/b.dart',"import 'a.dart';\nclass B {}\n")
            put('lib/features/demo/domain/c.dart',"import 'd.dart';\nclass C {}\n")
            put('lib/features/demo/domain/d.dart',"class D {}\n")
            put('lib/features/demo/widgets/demo_page.dart',
                "class DemoPage extends StatelessWidget { int run(int n) { return n; } }\n")
            put('lib/features/demo/data/sqlite_a_repository.dart','class SqliteARepository {}\n')
            put('lib/features/demo/data/sqlite_b_repository.dart','class SqliteBRepository {}\n')
            before=repo/'before.json'
            ok(sys.executable,'-B','tool/architecture_health.py','--output',str(before))
            original=json.loads(before.read_text())
            self.assertEqual(original['counts']['scc'],1)
            def gate():
                r=invoke(sys.executable,'-B','tool/architecture_gate.py',
                         '--before',str(before),'--history',str(before),'--json')
                return r,json.loads(r.stdout)
            r,report=gate()
            self.assertEqual(r.returncode,0,r.stderr)
            self.assertEqual(report['status'],'PASS')
            # A legitimate increase in decisions is reviewed but not blocked.
            put('lib/features/demo/widgets/demo_page.dart',
                "class DemoPage extends StatelessWidget { int run(int n) { if (n>0) return n; return 0; } }\n")
            r,report=gate()
            self.assertEqual(r.returncode,0,r.stderr)
            self.assertEqual(report['status'],'PASS_WITH_WARNINGS')
            self.assertIn('METHOD_GROWTH',{x['code'] for x in report['task_delta']['warnings']})
            # Remove old cycle; replace with another cycle (same SCC count).
            put('lib/core/demo/b.dart',"import '../../features/demo/domain/c.dart';\nclass B {}\n")
            put('lib/features/demo/domain/d.dart',"import 'c.dart';\nclass D {}\n")
            put('lib/features/demo/widgets/demo_page.dart',
                "import 'package:drift/drift.dart';\nclass DemoPage extends StatelessWidget { int run(int n) { if (n>0) return n; return 0; } }\n")
            put('lib/features/demo/data/sqlite_a_repository.dart',
                "import 'sqlite_b_repository.dart';\nclass SqliteARepository {}\n")
            r,report=gate()
            self.assertEqual(r.returncode,1,r.stderr)
            delta=report['task_delta']
            self.assertEqual(delta['count_delta']['scc'],0)
            self.assertEqual(len([x for x in delta['blockers'] if x['code']=='NEW_CYCLIC_EDGE']),2)
            rules={x['candidate']['rule'] for x in delta['blockers'] if x['code']=='NEW_LAYER_BOUNDARY'}
            self.assertEqual(rules,{'core_to_feature','view_infrastructure_sdk',
                                    'repository_dependency_same_feature'})
            # Incomplete AST cannot silently pass.
            put('lib/features/demo/domain/d.dart',"import 'missing.dart';\nclass D {}\n")
            r,report=gate()
            self.assertEqual(r.returncode,2)
            self.assertEqual(report['status'],'BLOCKED')
            self.assertIn('unresolved local imports',report['error'])


if __name__=='__main__':
    unittest.main()
