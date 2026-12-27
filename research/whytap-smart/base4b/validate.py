"""Check prompt invariants, safe Edit command mapping and the frozen test partition. No model needed."""
from bench import *
def verify():
    rows=cases(); msgs=messages(rows)
    for r in rows:
        msg=msgs[r['idx']]
        original=copy.deepcopy(msg)
        for k in ('base','hint','prompt','both','tool'):
            m=make(r,msg,k)
            assert msg==original and [v['role'] for v in m]==['system','user']
            data=m[1]['content'];src=msg[1]['content']
            if r.get('vocab'):
                assert json.loads(data.split('\n\n')[0][7:])==r['vocab']
            if r['task']=='smart':
                assert data.endswith(src[src.index('<transcript>\n'):])
            else:
                assert data.split('\n\n')[-1]==src.split('\n\n')[-1]
                if r.get('precedingCommand'):assert any('precedingCommand' in x for x in data.split('\n\n'))
    text='Синий фон. Синий фон.'
    test=[('EDIT 2 => Белый фон.','Синий фон. Белый фон.'),('EDIT 1 => Зелёный фон.','Зелёный фон. Синий фон.'),('WAIT',text),('NONE',text)]
    a=replay([dict(task='edit',mode='smart',previous=text,speech='Поменяй цвет.',lang='ru',live=True,answer=ed.tool_decode(s,text)) for s,t in test],True)
    assert [r['text'] for r in a]==[t for s,t in test]
    for s in ('EDIT 0 => foo','EDIT 3 => foo','DELETE 1\nDELETE 2','APPEND foo\nEDIT 1 => bar','EDIT 1 => a\nDELETE 1','EDIT 2 =>','WAIT ...','{"action":"edit"}'):
        assert not ed.tool_decode(s,text),s
    print(len(rows),'cases, preserved all vocab and input, verified decoder')
if __name__=='__main__':verify()
