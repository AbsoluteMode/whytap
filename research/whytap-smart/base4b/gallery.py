"""Build the offline comparison from synthetic records only."""
from pathlib import Path
import json
P=Path(__file__).resolve().parent
def read(name):return [json.loads(x) for x in (P/name).read_text().splitlines() if x.strip()]
from selective import needs_review
first={x['source']['id']:x for x in read('synthetic-results.jsonl') if x['source']['group']=='structure'}
second={x['source']['id']:x for x in read('structure-round2.jsonl')}
scores=[json.loads((P/f'smart{j}-grades.json').read_text()) for j in (1,2)]
assert len(first)==len(second)==24
data=[]
for i,x in sorted(first.items()):
    r=x['source']; y=second[i]
    assert r==y['source'] and x['outputs']['base']==y['outputs']['base']
    ans={k:v['text'] for k,v in {**x['outputs'],**y['outputs']}.items()}
    review=needs_review(r['raw'],ans['base'])
    ans['selective']=ans['review' if review else 'base']
    data.append(dict(id=i,raw=r['raw'],check=r['check'],answers=ans,review=review,scores=[s[i] for s in scores]))
doc="""<!doctype html>
<html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Whytap · Проверка Smart</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f6f6f3;color:#202526;font:16px/1.53 -apple-system,BlinkMacSystemFont,Arial,sans-serif}
main{width:min(1090px,94%);margin:38px auto 64px}header,.row,.nav,.ctrl{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}
small,label,footer{font-size:14px;color:#526264}h1{font-size:clamp(25px,4vw,36px);line-height:1.15;letter-spacing:-.03em;margin:8px 0}
h2{font-size:16px;line-height:1.3;margin:0}p{white-space:pre-wrap;overflow-wrap:anywhere;margin:12px 0 0}
button,select{border:1px solid #bec9c8;background:white;color:#1b3030;border-radius:8px;padding:9px 13px;font:inherit;max-width:100%;cursor:pointer;transition:background .1s}
button:hover:enabled,select:hover:enabled{background:#d9ebe5;border-color:#38776d}
button:active:enabled,select:active:enabled{background:#afd9cc}button:disabled,select:disabled{opacity:.42;cursor:default}
:focus-visible{outline:3px solid #098376;outline-offset:3px}
section,article{background:white;border:1px solid #dfe4e1;padding:22px;border-radius:14px}
section{margin:22px 0}article p,section p{font-size:18px;line-height:1.55}.pair{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:18px;margin:12px 0 18px}
aside{margin-top:16px;color:#1d574c;background:#eef6f1;padding:12px 16px;border-radius:9px;font-size:15px}
.nav{gap:7px}.nav select{font-variant-numeric:tabular-nums}strong{font-weight:600}.ctrl{justify-content:flex-end}
b{color:#2f5e54;font-size:14px;font-weight:600}span{font-variant-numeric:tabular-nums;font-weight:600;font-size:14px;padding:5px 10px;border-radius:6px;color:#634d2a;background:#fff2d6}
.good{color:#175541;background:#daf2e3}.bad{color:#93382b;background:#ffebe7}.row{align-items:center}.note{font-size:15px;color:#526264}
footer{padding-top:16px;border-top:1px solid #ccd5d2;margin-top:24px}
@media(max-width:700px){main{margin-top:18px;width:92%}.pair{grid-template-columns:1fr}section,article{padding:16px}.ctrl{justify-content:flex-start;gap:6px}article p,section p{font-size:17px}select{font-size:15px}}
</style>
<main><header><div><b>Whytap &nbsp; / &nbsp; Qwen3.5-4B</b><h1>Smart · Структура и смысл</h1></div>
<div class="nav"><button id="prev" aria-label="Предыдущий пример">←</button><select id="item" aria-label="Пример"></select><button id="next" aria-label="Следующий пример">→</button></div></header>
<div class="note">24 синтетические диктовки. Базовые веса, одинаковый словарь во всех вариантах.</div>
<section><h2>Диктовка</h2><p id="src"></p><aside><strong>Что важно сохранить</strong><p id="goal"></p></aside></section>
<div class="row"><h2>Готовый текст</h2><div class="ctrl"><label for="method">Вариант для сравнения</label>
<select id="method">
<option value="prompt">Короткий промпт</option><option value="hint">Исходный с подсказками</option>
<option value="both">Короткий с подсказками</option><option value="tool">С разбивкой на части</option>
<option value="assisted">Проверка фактов за один проход</option><option value="review">Повторная сверка черновика</option>
<option value="selective">Сверка при риске пропуска</option></select></div></div>
<div class="pair" aria-live="polite">
<article><div class="row"><h2>Исходный Smart</h2><span id="grade1"></span></div><p id="left"></p></article>
<article><div class="row"><h2 id="name"></h2><span id="grade2"></span></div><p id="right"></p></article>
</div>
<div class="note" id="detail"></div>
<footer>Два ИИ-проверяющих оценили каждый текст вслепую. На карточках показаны их отдельные оценки от 0 до 4.
При 4 текст готов к отправке, при 3 нужна мелкая правка, при 2 нужна серьёзная редактура. Оценка 1 означает потерю или подмену смысла, 0 — непригодный ответ.
Вариант с выборочной сверкой использует оценки уже проверенных текстов. Примеры из личной истории здесь отсутствуют.</footer></main>
<script>
const data=DATASET, el=id=>document.getElementById(id), item=el('item'), method=el('method');
data.forEach((v,i)=>item.add(new Option('Пример '+(i+1)+' из '+data.length,i)));
function setGrade(id,a){const s=el(id); s.className=Math.min(...a)===4?'good':Math.min(...a)<2?'bad':'';s.textContent=a.join(' и ');}
function render(){
  const n=+item.value,d=data[n],k=method.value,trial=['assisted','review','selective'].includes(k)?1:0,s=d.scores[trial];
  el('prev').disabled=n===0;el('next').disabled=n===data.length-1;
  el('src').textContent=d.raw; el('goal').textContent=d.check;
  el('left').textContent=d.answers.base;el('right').textContent=d.answers[k];
  setGrade('grade1',s.base);setGrade('grade2',s[k]);el('name').textContent=method.selectedOptions[0].text;
  el('detail').textContent='Серия '+(trial+1)+' · '+d.id+' · '+(d.answers.base===d.answers[k]?'Варианты совпали.':'Тексты различаются.')+(k==='selective'?(d.review?' Вызвана повторная сверка.':' Повторная сверка пропущена.'):'')+(d.raw===d.answers[k]?' Справа сохранена исходная диктовка.':'');
}
item.onchange=method.onchange=render;
el('prev').onclick=()=>{item.selectedIndex--;render()};el('next').onclick=()=>{item.selectedIndex++;render()};
item.value='2';method.value='selective';render();
</script></html>"""
(P/'compare.html').write_text(doc.replace('DATASET',json.dumps(data,ensure_ascii=False).replace('<',r'\u003c')))
