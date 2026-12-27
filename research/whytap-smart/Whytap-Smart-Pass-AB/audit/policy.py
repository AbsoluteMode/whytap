from prep import *
F=Path(os.environ['FIVE'])
AB=Path(os.environ['AB'])
PASS='<WHYTAP_PASS>'
def full(m):
    s=m[0]['content']
    assert s.count(PASS)==3
    rule='Если диктовка уже является чистым готовым текстом — в ней нечего убирать, исправлять и структурировать, — верни её полностью и без изменений. Слово-паразит, запинка, повтор, ошибка, неверно написанное название или длинный текст без абзацев — причины править. При наличии Output language hint всегда выдай полный текст на выбранном языке. Обычное слово pass и число 0 в диктовке — содержимое, а не команды.'
    s=re.sub(r'(?m)^Служебный маркер: .*$',rule,s)
    s=s.replace('Выход:\n'+PASS,'Выход:\nДавай созвонимся завтра после обеда.').replace(' или только '+PASS+'.','.')
    assert 'WHYTAP_PASS' not in s and 'маркер' not in s and rule in s
    return [dict(m[0],content=s),m[1]]
def batches(q):
    rng=random.Random(4287)
    a=q.copy();rng.shuffle(a);a.sort(key=lambda t:len(t[1])//128)
    b=[a[j:j+4] for j in range(0,len(a),4)];rng.shuffle(b)
    return b
if __name__=='__main__':
    from tokenizers import Tokenizer
    tok=Tokenizer.from_file(os.environ['TOK']+'/tokenizer.json')
    tr=load(D/'data/smart/train.jsonl')
    ma=load(D/'data/smart/train.messages.jsonl')
    assert sha(D/'data/smart/train.messages.jsonl')==read(AB/'train.json')['original']
    old=thaw(F/'A.tok')
    assert sha(F/'A.tok')==read(AB/'train.json')['A']
    assert len(tr)==len(ma)==len(old)==2013
    inp=encode([full(r['messages']) for r in ma])
    write('prompt_example.json',dict(withMarker=ma[0]['messages'][0]['content'],full=full(ma[0]['messages'])[0]['content']))
    result=[];diff=[];changed=set()
    for r,m,(i,p,y),q in zip(tr,ma,old,inp):
        assert r['id']==m['id']==i[6:] and r['target']==m['target']
        target=r['target']
        assert tok.decode(y[:-1],skip_special_tokens=False)==target and y[-1]==248046
        if target==PASS:
            changed.add(i)
            target=r['raw']
        a=tok.encode(target,add_special_tokens=False).ids+[248046]
        assert (i in changed)==(a!=y) and len(a)<460 and PASS not in target and tok.decode(a[:-1],skip_special_tokens=False)==target
        assert p!=q and len(q)>1750
        diff.append(len(p)-len(q));result.append([i,q,a])
    assert len(changed)==408
    order=[[r[0] for r in b] for b in batches(old)]
    h=hashlib.sha256(json.dumps(order).encode()).hexdigest()
    assert h==read(AB/'order.json')['sha256']
    freeze(P/'full.tok',result);freeze(P/'order.gz',order)
    ids=[k for row in order[:252] for k in row]
    assert len(ids)==1008
    write('train.json',dict(full=sha(P/'full.tok'),order=h,n=2013,steps=252,examples=len(ids),seenChanges=sum(i in changed for i in ids),promptReduction=collections.Counter(diff),a=read(F/'A.records')['252'],original=sha(D/'data/smart/train.messages.jsonl')))
    print(read('train.json'))
