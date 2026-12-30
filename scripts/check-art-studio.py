"""Exercise the packaged CLI and stdio MCP with disposable, project-local artwork."""
import argparse
import base64
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('binary',type=Path)
    parser.add_argument('--output',type=Path)
    parser.add_argument('--fixtures',type=Path,help='write disposable inputs for the AppKit Canvas check and exit')
    parser.add_argument('--samples',type=Path,help='directory containing two or more test ArtCard JSON files')
    args=parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        env=dict(os.environ,NEKYIA_CANVAS_DIR=folder)
        def cli(op, obj):
            cmd=[str(args.binary), op]
            return json.loads(subprocess.check_output(cmd, input=json.dumps(obj).encode(),env=env,timeout=45))
        def png(data,name):
            raw=base64.b64decode(data,validate=True)
            assert raw[:8]==b'\x89PNG\r\n\x1a\n'
            if args.output:
                args.output.mkdir(exist_ok=True,parents=True)
                (args.output/(name+'.png')).write_bytes(raw)
            return struct.unpack('>II',raw[16:24])
        with subprocess.Popen([str(args.binary),'stdio'],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as p:
            counter=0
            def mcp(action,**kw):
                nonlocal counter
                counter+=1
                request={'jsonrpc':'2.0','method':'tools/call','params':{'name':'canvas_'+action,'arguments':kw},'id':counter}
                print(json.dumps(request),file=p.stdin,flush=True)
                reply=json.loads(p.stdout.readline())
                assert reply['id']==counter
                result=reply['result']
                assert not result['isError'],result
                blocks=result['content']
                assert blocks[-1]['type']=='text'
                for image in blocks[:-1]:
                    assert image['type']=='image' and image['mimeType']=='image/png'
                return json.loads(blocks[-1]['text']),[b['data'] for b in blocks[:-1]]
            try:
                if args.fixtures:
                    # Exercise the actual package codec, including the private scene data.
                    pair=[]
                    for label, ink in [('Optics','#e3efff'), ('Spectrum','#ffd89d')]:
                        card,_=mcp('draw',title=label,group='Type study',width=820,height=580,
                                   background='#151517',layers=[dict(id='name',type='text',text=label,
                                   x=48,y=150,w=720,h=180,fontSize=84,fill=ink)],
                                   controls=[dict(id='size',label='Size',layer='name',
                                   property='fontSize',min=16,max=110,value=84)])
                        pair.append(cli('handoff',{'id':card['id']})['card'])
                    args.fixtures.mkdir(exist_ok=True,parents=True)
                    (args.fixtures/'pair.json').write_text(json.dumps(pair),encoding='utf-8')
                    # The external HTML sample must stay outside the two-version group.
                    (args.fixtures/'sample.html').write_text(
                        '<!doctype html><meta charset="utf-8"><title>Preview</title>'
                        '<body style="background:#151517;color:#e3efff;font:88px system-ui">Preview',
                        encoding='utf-8')
                    return
                card,_=mcp('draw',title='Composition',width=820,height=580,layers=[
                    dict(id='title',type='text',x=26,y=20,w=700,h=130,text='PRISM',fontSize=96,fill='#eeeeee',mobile={'fontSize':62}),
                    dict(id='circle',type='ellipse',x=40,y=190,w=180,h=180,fill='#eeeeee',
                         motion=[dict(transform='translateX(0px)'),dict(transform='translateX(390px)')])],duration=2000)
                key=card['id']
                meta,frames=mcp('timeline',id=key,times=[0,1000,2000])
                assert len(set(frames))==3 and meta['times']==[0,1000,2000]
                for n,frame in enumerate(frames):assert png(frame,'frame'+str(n))==(820,580)
                _,crop=mcp('view',id=key,crop=dict(x=12,y=5,w=310,h=130))
                assert png(crop[0],'crop')==(310,130)
                result,_=mcp('inspect',id=key,x=40,y=22)
                assert result['hits']==['title']
                print('MCP · layers, crop, WAAPI timeline OK',flush=True)
                if args.samples:
                    ids=[]
                    for file in sorted(args.samples.glob('*.json')):
                        sample=json.loads(file.read_text())
                        obj={k:sample[k] for k in ['content','title','width','height','kind']}
                        ids.append(cli('publish',obj)['id'])
                else:
                    second=cli('edit',{'id':key,'changes':[{'id':'circle','fill':'#777777'}]})
                    ids=[key,second['id']]
                _,sheet=mcp('compare',ids=ids,blind=True)
                print('Blind contact sheet',png(sheet[0],'blind'),flush=True)
                for n,key in enumerate(ids):
                    obj=cli('render',dict(id=key,width=390,height=844))
                    assert png(obj['images'][0],'mobile'+str(n))==(390,844)
                    if args.samples:
                        _,frames=mcp('timeline',id=key,times=[100,1300])
                        assert len(set(frames))==2,'static animation'
                        for t,data in enumerate(frames):png(data,f'sample{n}-{t}')
                        src=cli('handoff',{'id':key})
                        assert 'nekyia:seek' in src['card']['content'] and len(src['scene']['controls'])>=3
                print('Prism Studio · mobile, comparisons, source OK',flush=True)
            finally:
                p.stdin.close()
                p.wait(timeout=8)
if __name__=='__main__':main()
