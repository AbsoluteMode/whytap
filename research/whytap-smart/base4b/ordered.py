"""Control JSON order for Edit, vary only the presentation of previous and speech."""
import json,re,copy
def fields(msg,first):
    out=copy.deepcopy(msg)
    prefix,payload=out[1]['content'].rsplit('\n\n',1)
    data=json.loads(payload)
    assert set(data)=={'speech','previous'} and first in data
    # Keep the original JSON escaping byte for byte.
    chunks={}
    end=1
    for _ in range(2):
        start=end
        k,pos=json.JSONDecoder().raw_decode(payload,start)
        assert payload[pos]==':'
        val,pos=json.JSONDecoder().raw_decode(payload,pos+1)
        assert data[k]==val
        chunks[k]=payload[start:pos]
        end=pos+1
    assert end==len(payload)
    out[1]['content']=prefix+'\n\n{'+chunks.pop(first)+','+next(iter(chunks.values()))+'}'
    assert json.loads(out[1]['content'].rsplit('\n\n',1)[1])==data
    return out
def examples(msg):
    out=fields(msg,'previous')
    user=out[1]['content']
    smart='Transcription mode: smart\n' in user
    append='["append", [], "Will you come?"]' if smart else '["append", [], ""]'
    out[0]['content']+="""

Examples. Each is a separate recording. Return only the array for the actual input.
previous: Tea is hot. Milk is hot.
speech: Change milk to
["wait", [], ""]
speech: Change milk to cold and also
["wait", [], ""]
speech: Change milk to cold.
["edit", [["Milk is hot", "Milk is cold"]], ""]
speech: Change milk to cold. And add that the cake is ready.
["both", [["Milk is hot", "Milk is cold"]], "The cake is ready."]
speech: Will you come?
"""+append+"""
previous: Tea is hot. Milk is cold.
precedingCommand: Change milk to cold.
speech: Actually, warm.
["edit", [["Milk is cold", "Milk is warm"]], ""]
speech: Yes, perfect.
["none", [], ""]
Decide by the NEW speech only. If any part trails off and another word is required, the only correct answer is ["wait", [], ""]."""
    return out
