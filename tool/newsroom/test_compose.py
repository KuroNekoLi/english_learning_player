"""Small synthetic regression tests, never used as release evidence."""
import unittest
from pathlib import Path
from compose import find_pair,question,compose
from review_gate import assess

def cue(en,zh):
    return dict(en=en,zh=zh,teach=[('transport','交通運輸')],score=5,index=0)
def article(c):
    return dict(cues=[c],topics=['交通'],duration=8000,grammar={})

class EditorialChecks(unittest.TestCase):
    def test_requires_both_languages(self):
        one=article(cue('Transport has become expensive.','交通變得昂貴。'))
        two=article(cue('Transport has been disrupted.','服務中斷。'))
        self.assertIsNone(find_pair([one,two]))
        two['cues'][0]['zh']='交通已經中斷。'
        self.assertEqual(find_pair([one,two])[1:3],('transport','交通'))

    def test_no_duplicate_pseudo_pair(self):
        one=article(cue('Transport has become expensive.','交通變得昂貴。'))
        self.assertIsNone(find_pair([one,one]))

    def test_same_pos_and_reconstruction(self):
        c=cue('We need better transport.','我們需要更好的交通。')
        s=article(c)
        s['grammar']={'transport':'noun','train':'noun','subway':'noun','replace':'verb'}
        f=question(s,c)
        self.assertEqual(set(f['options']),{'train','subway','transport'})
        self.assertEqual(f['question'].splitlines()[-1].replace('_____',f['options'][f['answer']]),c['en'])

    def test_missing_meaning_choices(self):
        c=cue('We need better transport.','我們需要更好的交通。')
        with self.assertRaises(ValueError):question(article(c),c)

    def test_numeric_and_no_forced_pair(self):
        c=cue('The journey takes 34 days.','旅程要三十四天。')
        c['teach']=[]
        s=article(c)
        s.update(title='Journey',source={},pins={})
        item=compose([s],5)['items'][0]
        self.assertNotIn('pair',item)
        self.assertEqual(item['options'][item['answer']],'34')
        self.assertEqual(len(set(item['options'])),3)

    def test_untrusted_review_cannot_advance(self):
        p={'revision':'r','manifestSha256':'m','items':[{'id':'1','clipHash':'x','allCues':2,'answer':0,'checks':{'quiz':'x'}}]}
        r=dict(schema='elp.review-result/1',author='A',reviewer='A',scope='local-preview',
               revision='r',manifestSha256='m',items=[])
        with self.assertRaisesRegex(ValueError,'Self review'):assess(p,r,Path('.'))
        r['reviewer']='B'
        with self.assertRaisesRegex(ValueError,'Incomplete article'):assess(p,r,Path('.'))
        r['items']=[dict(id='1',clipHash='x',reviewedCues=[0],blindAnswer=0)]
        with self.assertRaisesRegex(ValueError,'Missing or duplicate'):assess(p,r,Path('.'))
        r['items'][0].update(reviewedCues=[0,1],blindAnswer=2)
        with self.assertRaisesRegex(ValueError,'Blind answer'):assess(p,r,Path('.'))
        r['items'][0].update(blindAnswer=0,optionReasons=['reason one','reason two','reason three'],
                            openIssues=[],checks={'quiz':{'status':'PASS','note':'x'*20,'evidenceSha256':'0'*64}})
        with self.assertRaisesRegex(ValueError,'Evidence absent'):assess(p,r,Path('.'))

if __name__=='__main__':unittest.main()
