"""Multi-issue checks use synthetic text and never contact a remote service."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
import json

from compose import focus_cue
from daily import append, bundle, INDEX, LiveFeed, stamp
from pack import compile_issue, parser
from sources import read, write


class DailyTests(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def edition(self, name):
        folder = self.root
        (folder/(name+'.srt')).write_text(
            '1\n00:00:00,000 --> 00:00:02,000\nOn hold.\n暫停。', encoding='utf8')
        issue = folder/'issue.json'
        write(issue, dict(items=[dict(local=name,title=name,anchor='hold',
            question='Which phrase?',answer=0,options=['On hold','On foot','On time'],why='暫停')]))
        args=parser().parse_args(['--local',str(folder),'--output',str(folder),
                                 '--issue',str(issue),'--cache',str(folder)])
        with redirect_stdout(StringIO()):
            return compile_issue(args)

    def test_live_history_is_idempotent(self):
        a = self.edition('first')
        append(self.root,a.name,'2026-12-17T16:00:00Z')
        feed = LiveFeed(self.root)
        b = self.edition('later')
        append(self.root,b.name,'2026-12-18T16:00:00Z')
        append(self.root,b.name,'2026-12-20T16:00:00Z')
        feed.reload()
        rows=json.loads(feed.snapshot[0])
        self.assertEqual([r['editionId'] for r in rows],[b.name,a.name])
        self.assertEqual(rows[0]['issuedAt'],'2026-12-19T00:00:00+08:00')
        self.assertEqual(len(read(self.root/INDEX)['issues']),2)
        bundle(self.root, self.root/'public')
        self.assertEqual([p.name for p in (self.root/'public').iterdir()],['current.json'])
        self.assertEqual(read(self.root/'public/current.json'),rows)

    def test_failed_append_never_replaces_live_index(self):
        a = self.edition('first')
        append(self.root,a.name,'2026-12-18T09:00:00+08:00')
        feed = LiveFeed(self.root)
        known = feed.snapshot
        pointer = self.root/INDEX
        before = pointer.read_bytes()
        b = self.edition('broken')
        (b/'assets/news.json').write_text('[]')
        with self.assertRaises(ValueError):
            append(self.root,b.name,'2026-12-19T09:00:00+08:00')
        self.assertEqual(pointer.read_bytes(),before)
        pointer.write_text('invalid')
        with self.assertRaises(ValueError):
            feed.reload()
        self.assertIs(known,feed.snapshot)

    def test_no_implicit_timezone_or_untrusted_paths(self):
        with self.assertRaises(ValueError):
            stamp('2026-12-18T09:00')
        with self.assertRaises(ValueError):
            append(self.root,'../outside','2026-12-18T09:00:00Z')
        self.assertFalse((self.root/INDEX).exists())

    def test_suitable_title_overlap_beats_an_unrelated_tag(self):
        actual=dict(en='Will the golf deal work out?', index=2, score=4)
        late=dict(en='This investment is a risk.', index=36, score=8)
        self.assertIs(focus_cue(dict(title='The golf deal',cues=[late,actual])),actual)
