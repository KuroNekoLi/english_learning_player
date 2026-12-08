#!/usr/bin/env python3
"""Read-only Dart architecture inventory. Run from repo root, no cloud access."""
import argparse, collections, hashlib, itertools, json, pathlib, posixpath, re, subprocess
from difflib import SequenceMatcher

def git(*args):
    return subprocess.check_output(['git',*args],text=True,encoding='utf-8').rstrip("\n")
def module(f):
    p=f.split('/')
    return '/'.join(p[1:3]) if len(p)>3 and p[1] in ('core','features') else '/'.join(p[1:2])
def layer(f):
    p=f.split('/')
    n=p[-1]
    if 'domain' in p: return 'domain'
    if 'widgets' in p or re.search(r'_(page|view|screen|widget|dialog|sheet|panel|tile|card|button)\.dart$',n): return 'view'
    if n.endswith('_view_model.dart'): return 'view_model'
    if n.endswith('_repository.dart'): return 'repository'
    if 'data' in p: return 'data'
    if 'services' in p: return 'service'
    if n.endswith(('_dependencies.dart','_provider.dart','_providers.dart')): return 'composition'
    return 'other'
def resolve(f,u):
    if u.startswith('package:english_learning_player/'): return 'lib/'+u.split('/',1)[1]
    if ':' in u: return None
    return posixpath.normpath(posixpath.join(posixpath.dirname(f),u))
def scc(graph):
    idx={}; low={}; stack=[]; on=set(); groups=[]
    def visit(v):
        idx[v]=low[v]=len(idx); stack.append(v); on.add(v)
        for w in sorted(graph[v]):
            if w not in idx:
                visit(w); low[v]=min(low[v],low[w])
            elif w in on: low[v]=min(low[v],idx[w])
        if low[v]==idx[v]:
            g=[]
            while True:
                w=stack.pop(); on.remove(w); g.append(w)
                if w==v: break
            if len(g)>1 or v in graph[v]: groups.append(sorted(g))
    for v in sorted(graph):
        if v not in idx: visit(v)
    return sorted(groups)
def normalize(tokens):
    # Approximate structural clones; identifiers/literals generalized; keywords retained.
    keep=set('if else for while do switch case default return throw try catch finally await async new const final var null true false this super is as in break continue yield void late required assert'.split())
    return tuple('ID' if re.fullmatch(r'[A-Za-z_$][\w$]*',t) and t not in keep else 'LIT' if re.match(r"""^(?:['"]|[0-9])""",t) else t for t in tokens)
def source_digest():
    h=hashlib.sha256()
    for f in sorted(pathlib.Path('lib').rglob('*.dart')):
        if f.name.endswith(('.g.dart','.freezed.dart')): continue
        h.update(f.as_posix().encode()+b'\0'+f.read_bytes()+b'\0')
    return h.hexdigest()
def main():
    ap=argparse.ArgumentParser()
    ap.add_argument('--output',default='-')
    args=ap.parse_args()
    before=source_digest()
    head_before=git('rev-parse','HEAD')
    ast=json.loads(subprocess.check_output(['dart','--packages=.dart_tool/package_config.json','tool/architecture_health_ast.dart'],text=True,encoding='utf-8'))
    files={a['file']:a for a in ast}
    view_files={f for f,a in files.items() if any(re.search(r'\b(?:ConsumerState|State|ConsumerWidget|ConsumerStatefulWidget|StatelessWidget|StatefulWidget|HookConsumerWidget|HookWidget)\b', c.get('extends') or '') for c in a['classes'])}
    def role(f):
        return 'view' if f in view_files else layer(f)
    graph={f:set() for f in files}
    edges=[]; issues=[]; unresolved=[]
    def flag(rule,f,d,target):
        issues.append(dict(rule=rule,file=f,line=d['line'],target=target,conditional=d['conditional']))
    for f,a in files.items():
        for d in a['deps']:
            u=d['uri']
            if not u: continue
            t=resolve(f,u)
            if t in files:
                graph[f].add(t); edges.append(dict(source=f,target=t,line=d['line'],kind=d['kind'],conditional=d['conditional']))
            elif t and t.startswith('lib/'): unresolved.append(dict(file=f,uri=u,line=d['line']))
            if layer(f)=='domain':
                if u.startswith(('package:flutter/material','package:flutter/widgets','package:flutter/cupertino','dart:ui','package:cloud_firestore','package:firebase_','package:just_audio','package:flutter/services')): flag('domain_platform_ui_sdk',f,d,u)
                if t in files and layer(t) in ('view','view_model','repository','data','composition'): flag('domain_outward_layer',f,d,t)
            if f.startswith('lib/core/') and t in files and t.startswith('lib/features/'): flag('core_to_feature',f,d,t)
            if role(f)=='view':
                if u.startswith(('package:cloud_firestore','package:firebase_','package:drift/','package:sqlite3/','package:just_audio','package:flutter/services','package:google_sign_in','package:file_picker')): flag('view_infrastructure_sdk',f,d,u)
                if t in files and (t.startswith(('lib/core/db/','lib/core/firebase/','lib/core/platform/')) or (layer(t) in ('repository','data') and re.search(r'(sqlite|firebase|repository|transport|gateway)',t))): flag('view_infrastructure_import',f,d,t)
            if layer(f)=='repository' and t in files and layer(t)=='repository': flag('repository_dependency_cross_feature' if module(f)!=module(t) else 'repository_dependency_same_feature',f,d,t)
    groups=scc(graph)
    components=[dict(files=g,edges=[e for e in edges if e['source'] in g and e['target'] in g]) for g in groups]
    cross=collections.Counter((module(e['source']),module(e['target'])) for e in edges if module(e['source'])!=module(e['target']))
    mods=[]
    for m in sorted(set(map(module,files))):
        out={b for (a,b) in cross if a==m}; inc={a for (a,b) in cross if b==m}
        mods.append(dict(module=m,files=sum(module(f)==m for f in files),fan_in=len(inc),fan_out=len(out),out_edges=sum(n for (a,b),n in cross.items() if a==m),in_edges=sum(n for (a,b),n in cross.items() if b==m),out_modules=sorted(out),in_modules=sorted(inc)))
    classes=[]; methods=[]; token_lists=[]
    for f,a in files.items():
        for c in a['classes']:
            ms=[m for m in a['methods'] if m['class']==c['name'] and c['line']<=m['line']<=c['end']]
            classes.append(dict(file=f,name=c['name'],line=c['line'],end=c['end'],span=c['end']-c['line']+1,methods=len(ms),complexity_sum=sum(m['complexity'] for m in ms),max_complexity=max((m['complexity'] for m in ms),default=0)))
        for m in a['methods']:
            methods.append(dict(file=f,**{k:v for k,v in m.items() if k!='tokens'},span=m['end']-m['line']+1,token_count=len(m['tokens'])))
            token_lists.append(tuple(m['tokens']))
    # Exact whole-body duplicates and exact contiguous fragments >= 60 tokens.
    windows=collections.defaultdict(list)
    for i,ts in enumerate(token_lists):
        if len(ts)<60: continue
        for j in range(len(ts)-59):
            windows[ts[j:j+60]].append(i)
    def independent(i,j):
        a,b=methods[i],methods[j]
        return a['file']!=b['file'] or a['end']<b['line'] or b['end']<a['line']
    pairs=set()
    for ids in windows.values():
        ids=sorted(set(ids))
        for i,j in itertools.combinations(ids,2):
            if independent(i,j): pairs.add((i,j))
    clones=[]
    for i,j in sorted(pairs):
        a,b=token_lists[i],token_lists[j]
        match=SequenceMatcher(None,a,b,autojunk=False).find_longest_match()
        if match.size>=60:
            clones.append(dict(a=methods[i],b=methods[j],exact_shared_tokens=match.size,coverage=round(match.size/min(len(a),len(b)),3),whole_body=a==b))
    # Structural whole-body lookalikes (identifier/literal normalized), not proof of duplication.
    norm=collections.defaultdict(list)
    for i,ts in enumerate(token_lists):
        if len(ts)>=80: norm[normalize(ts)].append(i)
    shape=[]
    for ids in norm.values():
        if any(independent(i,j) for i,j in itertools.combinations(ids,2)):
            shape.append([methods[i] for i in ids])
    # Normalized contiguous fragments: ignore ubiquitous windows, require >=100 tokens
    # and >=50% coverage of the smaller body. This is a lead, never a violation.
    norm_tokens=[normalize(ts) for ts in token_lists]
    norm_windows=collections.defaultdict(set)
    for i,ts in enumerate(norm_tokens):
        for k in range(0,len(ts)-99,4): norm_windows[ts[k:k+100]].add(i)
    norm_pairs=set()
    ubiquitous=0
    for ids in norm_windows.values():
        if len(ids)>20: ubiquitous+=1; continue
        for i,j in itertools.combinations(sorted(ids),2):
            if independent(i,j): norm_pairs.add((i,j))
    fragments=[]
    for i,j in sorted(norm_pairs):
        a,b=norm_tokens[i],norm_tokens[j]
        match=SequenceMatcher(None,a,b,autojunk=False).find_longest_match()
        coverage=match.size/min(len(a),len(b))
        if match.size>=100 and coverage>=0.5:
            fragments.append(dict(a=methods[i],b=methods[j],normalized_shared_tokens=match.size,coverage=round(coverage,3)))
    errors=[dict(file=f,errors=a['errors']) for f,a in files.items() if a['errors']]
    after=source_digest()
    if before!=after or head_before!=git('rev-parse','HEAD'):
        raise SystemExit('Source or HEAD changed during audit; rerun after stabilization')
    result=dict(schema=1,head=git('rev-parse','HEAD'),branch=git('branch','--show-current'),source_sha256=after,working_tree_source_changes=git('status','--porcelain','--','lib').splitlines(),scope='lib/**/*.dart excluding *.g.dart and *.freezed.dart; syntax-only; all conditional alternatives',thresholds=dict(class_span=300,class_methods=25,method_span=80,decision_score=15,exact_clone_tokens=60,shape_clone_tokens=80,normalized_fragment_tokens=100,normalized_fragment_min_coverage=0.5,normalized_fragment_stride=4),counts=dict(files=len(files),lines=sum(a['lines'] for a in ast),classes=len(classes),methods=len(methods),internal_directives=len(edges),unique_edges=sum(map(len,graph.values())),scc=len(groups),clone_pairs=len(clones),shape_groups=len(shape),normalized_fragment_pairs=len(fragments),layer_candidates=len(issues)),parse_errors=errors,unresolved_local_imports=unresolved,modules=mods,module_edges=[dict(source=a,target=b,count=n) for (a,b),n in sorted(cross.items())],cycles=components,internal_edges=edges,layer_candidates=issues,classes=sorted(classes,key=lambda x:(-x['span'],x['file'])),methods=sorted(methods,key=lambda x:(-x['complexity'],x['file'],x['line'])),exact_clones=sorted(clones,key=lambda x:(-x['exact_shared_tokens'],x['a']['file'],x['b']['file'])),structural_clone_groups=shape,normalized_fragments=sorted(fragments,key=lambda x:(-x['normalized_shared_tokens'],x['a']['file'],x['b']['file'])),normalized_windows_skipped=ubiquitous)
    output=json.dumps(result,ensure_ascii=False,indent=2)+'\n'
    if args.output=='-': print(output,end='')
    else: pathlib.Path(args.output).write_text(output, encoding='utf-8')
if __name__=='__main__': main()
