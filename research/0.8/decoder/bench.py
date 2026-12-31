"""Measure incoming JSON only. Check output equality on every iteration."""
import csv, json, os, sys, tempfile, subprocess as sp
from pathlib import Path
engine, dest = [Path(p).resolve() for p in sys.argv[1:3]]
trees=[Path(p).resolve() for p in sys.argv[3:]]
cases={
    'ping': ('{"command":"ping"}',1100),
    'send': ('{"command":"send","to":1234567890,"message":"notice(ok)"}',400),
    'call': ('{"command":"toplevel_call","pid":123456,"goal":"member(X,[a,b,c])","options":"[limit(2)]"}',240),
    'unicode': (json.dumps({'command':'send','message':'café / 東京 / 😀 / é'*8},ensure_ascii=False),135),
    'slashes': (json.dumps({'src_text':'x("quoted").\npath(\'a\\\\b\').\n'*5}),80),
    'bmp': (json.dumps({'data':'λ猫ä'*12}),65),
    'pairs': (json.dumps({'data':'😀'*20}),70),
    'nested': (json.dumps({'rows':[{'p':[i,'value',False,None]} for i in range(10)]}),58),
    '1KiB': ('{"data":"'+'x'*1013+'"}',40),
    '16KiB': ('{"data":"'+'x'*16373+'"}',3),
}
repeat=int(os.getenv('REPEAT',12))
with tempfile.TemporaryDirectory() as tmp, dest.open('x') as out:
    bench=Path(tmp)/'decode.pl'
    bench.write_text('''
run :- forall(item(Id, Codes, N),
       (atom_codes(A, Codes), json_wire:decode_json_atom(A, Expected),
        forall(between(1,2,_), json_wire:decode_json_atom(A, Expected)),
        get_time(Start),
        forall(between(1,N,_), (json_wire:decode_json_atom(A, Parsed), Parsed == Expected)),
        get_time(End), T is (End-Start)*1000000/N,
        format('~w ~w~n',[Id,T]))).
''' + ''.join(f"item('{k}', {list(map(ord,v))}, {n}).\n" for k,(v,n) in cases.items()))
    writer=csv.writer(out)
    writer.writerow(['pair','position','variant','case','bytes','calls','us'])
    for i in range(repeat):
        order=trees[i%len(trees):]+trees[:i%len(trees)]
        for j,tree in enumerate(order):
            proc=sp.run([engine,'-q','-g',f"consult(json_wire),consult('{bench}'),(run->halt;halt(1))"],
                        cwd=tree,text=True,capture_output=True,timeout=60,env=dict(os.environ,TPL_LIBRARY_PATH=str(engine.parent/'library')))
            if proc.returncode or len(proc.stdout.splitlines())!=len(cases):
                raise ValueError((tree,proc.returncode,proc.stdout[:450],proc.stderr[:500]))
            for line in proc.stdout.splitlines():
                case,us=line.split()
                v,n=cases[case]
                writer.writerow([i+1,j+1,tree.name,case,len(v.encode()),n,float(us)])
            out.flush()
        print('round', i+1, flush=True)
