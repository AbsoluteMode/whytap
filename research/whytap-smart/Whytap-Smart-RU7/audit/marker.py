from metrics import *
def marker_stats(rows):
 out={}
 for v in ARMS:
    out[v]={}
    for kind in ['terms','repeats','corrections','all']:
        part=[z for z in rows if kind=='all' or kind==z['case']['kind']]
        assert all(simple(z['case']['dirty'])==simple(z['case']['plain']) for z in part)
        miss=[z for z in part if not grade(z['case'],'dirty',z[v]['dirty'])['ok']]
        bypass=[z for z in miss if z[v]['dirty']['action']=='pass']
        fixed=[z for z in bypass if grade(z['case'],'plain',z[v]['plain'])['ok']]
        out[v][kind]=dict(n=len(part),miss=len(miss),passOnMiss=len(bypass),plainOKAfterPass=len(fixed),pairedIDs=[z['case']['id'] for z in fixed],
            otherMisses=[z['case']['id'] for z in miss if z[v]['dirty']['action']!='pass'])
 return out
if __name__=='__main__':write('marker.json',marker_stats(load('test.jsonl')))
