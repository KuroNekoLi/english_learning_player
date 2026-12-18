from contextlib import redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, main
import io
from pack import parser, compile_issue, verify, feature
from sources import annotations, video_id, read, write, parse_srt

class TestIssue(TestCase):
    def test_exact_origin(self):
        self.assertEqual(video_id('https://youtu.be/9POBe7XUnCc?t=8'),'9POBe7XUnCc')
        for value in ['http://youtu.be/9POBe7XUnCc','https://host.invalid/watch?v=9POBe7XUnCc','https://youtu.be/../../../']:
            with self.assertRaises(ValueError):
                video_id(value)

    def test_learning_mismatch(self):
        with self.assertRaisesRegex(ValueError,'exact subtitle'):
            annotations({'source':{'originalBytesHash':'other'}},'current',[],[])

    def test_bad_time(self):
        with self.assertRaisesRegex(ValueError,'invalid cue'):
            parse_srt('1\n00:00:04,500 --> 00:00:02,000\nWait.\n等等。')

    def test_extractive_answer(self):
        notes={0:[['put off','延後']],1:[['pick up','拿起'],['move in','搬進']]}
        f=feature({},['We put off the vote.','pick up or move in'],notes,{},dict(sourceTitle='Vote'))
        self.assertEqual(f['options'][f['answer']],'put off')
        self.assertEqual(f['cue'],0)

    def test_text_only_repeat_safety(self):
        with TemporaryDirectory() as td,redirect_stdout(io.StringIO()):
            root=Path(td)
            (root/'sample.srt').write_text('1\n00:00:01,001 --> 00:00:03,000\nOn hold.\n暫停。',encoding='utf8')
            issue=root/'issue.json'
            item=dict(local='sample',title='Test',anchor='hold',question='Which phrase?',answer=0,
                      options=['On hold','On foot','On time'],why='暫停')
            write(issue,{'items':[item]})
            args=parser().parse_args(['--local',td,'--issue',str(issue),'--output',td,'--cache',td])
            dest=compile_issue(args)
            self.assertFalse(read(dest/'assets/news.json')[0]['sound'])
            self.assertEqual(dest,compile_issue(args))
            for field,bad in [('anchor','Nope'),('audioSha256','x'),('kitSha256','x'),('answer',4)]:
                write(issue,{'items':[{**item,field:bad}]})
                with self.assertRaises(ValueError):
                    compile_issue(args)
                self.assertEqual((root/'CURRENT').read_text(),dest.name)
            (dest/'assets/news.json').write_text('[]')
            with self.assertRaisesRegex(ValueError,'integrity'):
                verify(dest)

if __name__=='__main__':
    main()
