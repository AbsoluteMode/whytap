from pipeline import *
from prompts import COMMON,CLEAN,EDIT
def make(t,w,i):
    if t=='smart':
        spec="""Дай 5 ПАР на русском. Формат строки [номер,Vocab,rawA,targetA,rawB,targetB]. Один словарь из 5–9 перемешанных настоящих или реалистичных терминов на пару. Оба текста естественные из одной сферы, но самостоятельные и НЕ близнецы с одним заменённым словом. Должны отличаться по формулировке, контексту и намерению.
В A используй один термин из Vocab, ошибочно распознанный ASR, чтобы восстановление было понятно по звучанию И контексту. Исправь по словарю. В B похожая по звучанию речь, для которой подстановка из ТОГО ЖЕ Vocab неверна. В B никакого термина из списка. Обычное значение должно звучать естественно, не проговаривай «это не бренд», «именно слово», «который в словаре». Никаких заданий по объяснению каламбуров. Vocab взят из жизни, конкуренты и нерелевантные слова в разных местах. Если придумать минимальную пару трудно, в B просто жизненная ситуация с совсем другим названием, которое НЕ надо исправлять по Vocab. Адекватные ложные подсказки, не нарочитый абсурд.
1. Два разных рабочих сообщения с русско-английским смешением в raw. Распознавание разбило на отдельные слова название сервиса или аббревиатуру.
2. Два сообщения друзьям, одно из которых уже готово и не нуждается в редактуре (только B). Сходство никнейма с обычным словом.
3. Делегирование, три или четыре задачи, позднее уточнение отнести к первому поручению. 45+ слов в A и в B. Оформить список, ничего не потерять.
4. Переписка 55–100 слов, в каждом сообщении есть две темы с возвращением к первой и нерешённый вопрос. Абзацы. Употреби англицизм или сокращение как живой человек.
5. Два коротких запроса, один включает смену решения в середине, другой — неясность вроде «вроде бы», которую важно не убирать или «пока», которое меняет смысл."""
    else:
        spec=EDIT+"""
Сгенерируй 5 ПАР на русском для проверки использования предыдущей команды. Формат [номер,previous,speech,Vocab,командаA,патчиA,expectedA,командаB,патчиB,expectedB]. Строго две ситуации с ОДИНАКОВЫМ previous и speech, разная только precedingCommand. Обе — однозначный edit. Здесь патчи = [["уникальный фрагмент","замена"]], БЕЗ названия действия. expected — весь текст после правки.
В предыдущем сообщении два одинаковых значения у разных объектов. Например одинаковая стоимость двух работ. Предыдущая команда A изменила стоимость первой, B второй. Обе дают один текущий previous. Новая фраза — живая поправка вроде «Ой, всё же восемьсот», подходящая обоим объектам. По истории надо исправить только нужный. В каждом патче дай соседние слова из previous для однозначности. Результаты A и B ОБЯЗАНЫ различаться. Делай разные конструкции previous, не только «X — цена, Y — цена». Ранее применённая команда называет правильный объект и то же значение, что сейчас есть у объекта в previous. Нельзя путать старое и новое. Не генерируй другие действия.
1. Разные адресаты или ответственные. 2. Условие со сроком. 3. Прилагательное или качественный признак с согласованием. 4. Название места или сервиса по Vocab. 5. Большой previous из 3–5 предложений с посторонними подробностями и третьим похожим объектом, поправка числа. Порядок A и B для разных пар варьируй."""
    return COMMON+'\n'+CLEAN+'\n'+'Общая область — '+w+'.\n'+spec+'\nНомер — целое от 1 до 5. Верни строго пять JSON-массивов по одному на строку.'
def iterpairs():
    for i in range(120):
        t='smart' if i%2==0 else 'edit'
        j=(i*67+11)%240
        yield i,t,j,'p%03d'%i
def process(t,i,j,n,s):
    z=json.loads(s)
    assert type(z[0])==int and 1<=z[0]<=5
    k=z[0];key=n+'_'+str(k)
    group=dict(task=t,scene=j,origin='sol',pair=key,scenario=100+k,lang='ru')
    if t=='smart':
        _,vocab,a,x,b,y=z
        assert all(type(u)==str and u.strip() for u in (a,x,b,y))
        match=[w for w in vocab if w in x and w not in a]
        assert match and not any(w in (b if y==PASS else y) for w in vocab)
        assert norm(a)!=norm(b) and x!=y
        vocab=list(vocab)
        random.Random(i*12+k).shuffle(vocab)
        out=[dict(group,raw=u,target=z0,vocab=vocab,id=key+tag) for u,z0,tag in [(a,x,'a'),(b,y,'b')]]
    else:
        _,prev,speech,vocab,a,x,l,b,y,m=z
        assert all(isinstance(z0,str) and z0.strip() for z0 in (prev,speech,a,l,b,m))
        assert norm(a)!=norm(b) and l!=m and isinstance(x,list) and isinstance(y,list) and x!=y
        assert all(len(p)==1 and isinstance(p[0],list) and len(p[0])==2 and all(isinstance(val,str) for val in p[0]) for p in (x,y))
        ax=prev.find(x[0][0]);ay=prev.find(y[0][0])
        assert ax+len(x[0][0])<=ay or ay+len(y[0][0])<=ax
        out=[dict(group,live=True,mode=('fast' if (i//2+k)%2 else 'smart'),previous=prev,speech=speech,precedingCommand=u,target=['edit',z0,''],expected=o,vocab=vocab,id=key+tag) for u,z0,o,tag in [(a,x,l,'a'),(b,y,m,'b')]]
    assert isinstance(vocab,list) and all(isinstance(w,str) and w.strip() for w in vocab)
    return out
def processall():
    pairs=[];seen=set()
    for i,t,j,n in iterpairs():
        p=P/'bulk/sol'/(n+'.out')
        if not p.exists():continue
        for line in read(p).get('answer','').splitlines():
            try:out=process(t,i,j,n,line)
            except (TypeError,ValueError,KeyError,AttributeError,IndexError,AssertionError):continue
            if out[0]['pair'] in seen:continue
            seen.add(out[0]['pair']);pairs+=out
    return pairs
if __name__=='__main__':
    if sys.argv[1]=='prepare':
        for i,t,j,n in iterpairs():put('sol',n,make(t,W[j],i),4900)
    elif sys.argv[1]=='queue':
        while not all((P/'bulk/sol'/(n+'.out')).exists() for _,_,_,n in iterpairs()):time.sleep(5)
        rows=processall()
        rejects=check(rows)
        bad={r['pair'] for r in rows if r['id'] in rejects}
        save(D/'pairs.jsonl',rows);(D/'pruned.json').write_text(compact(rejects))
        accepted=[r for r in rows if r['pair'] not in bad]
        random.Random(14756).shuffle(accepted)
        for k in range(0,len(accepted),16):enqueue(accepted[k:k+16],1000+k//16)
        print('pairs',len(rows),len(accepted))
        (D/'pairs_done').touch()
    else:
        rows=processall();print(len(rows),Counter(check(rows).values()))
