from readout import *
def summary():
 data,o=collect()
 for a in ARMS:
  if len(o[a])!=785:continue
  def text(i):return o[a][i]['text']
  def exact(i):
   r=data[i]
   return text(i)==(r['target'] if r['target']!=PASS else r['raw'])
  def targetterm(i):
   r=data[i]
   return next(w for w in r['vocab'] if w in r['target'] and w not in r['raw'])
  authored=[i for i,r in data.items() if r['view']=='authored']
  long=[i for i,r in data.items() if r['view']=='long']
  dirty=[i for i in authored if data[i]['target']!=PASS]
  terms=[i for i in authored if data[i]['kind']=='term']
  lists=[i for i in authored if re.search(r'(?:^|\n)\s*(?:[-*•]|\d+[.)])\s+',data[i]['target'])]
  print(a,'exact on lists',sum(map(exact,lists)),len(lists),'long blank',sum('\n\n' in text(i) for i in long),
    'verbatim words on long',sum(aswords(text(i))==aswords(data[i]['raw']) for i in long),'verbatim words dirty',sum(aswords(text(i))==aswords(data[i]['raw']) for i in dirty))
  missing=[i for i in terms if targetterm(i) not in text(i)]
  print(a,'omitted term',[(i[6:],o[a][i]['action']) for i in missing])
  print('missing term by PASS',sum(o[a][i]['action']=='pass' for i in missing),'unchanged',sum(not o[a][i]['changed'] for i in missing))
if __name__=='__main__':summary()
