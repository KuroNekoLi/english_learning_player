"""Build a portable reading demo from fictional bilingual samples."""
from pathlib import Path
from tempfile import TemporaryDirectory

from pack import BASE, compile_issue, parser
from sources import write

STORIES = (
    ("Library after hours", "晚間圖書館", (
        ("The library will stay open until nine on Fridays.", "圖書館星期五會開到晚上九點。"),
        ("A volunteer will help visitors find books.", "一名志工會協助訪客找書。"),
        ("Readers can use the quiet room upstairs.", "讀者可以使用樓上的安靜閱覽室。"),
    ), ("晚上七點", "晚上九點", "午夜"), 1, "until nine 表示持續到九點。"),
    ("A repair cafe opens", "週末修理咖啡館", (
        ("The repair cafe will stay open until five.", "修理咖啡館會開到下午五點。"),
        ("Bring a broken lamp to the workshop.", "請帶一盞壞掉的燈來工作坊。"),
        ("Tools are available at the front desk.", "服務台有工具可以借用。"),
    ), ("下午三點", "下午四點", "下午五點"), 2, "until five 表示持續到五點。"),
    ("An evening walk", "晚間河邊散步", (
        ("The riverside path will stay open until ten.", "河畔步道會開到晚上十點。"),
        ("Please keep your dog on a leash.", "請用牽繩繫好你的狗。"),
        ("There is drinking water near the west gate.", "西門附近有飲水。"),
    ), ("下午四點", "晚上七點", "晚上十點"), 2, "until ten 表示持續到十點。"),
)


def write_story(folder, ordinal, story):
    title, chinese, lines, choices, answer, why = story
    stem = f"demo-{ordinal}"
    (folder / f"{stem}.srt").write_text("\n\n".join(
        f"{i+1}\n00:00:{i*4:02d},000 --> 00:00:{i*4+4:02d},000\n{en}\n{zh}"
        for i, (en, zh) in enumerate(lines)
    ) + "\n", encoding="utf-8")
    return dict(local=stem, title=title, zh=chinese, section="虛構練習", publisher="Newsroom 示範",
                anchor=lines[0][0], focus="stay open", question="這個地方開到幾點？",
                options=choices, answer=answer, why=why,
                **({"pair":chinese} if ordinal<2 else {}))


def build_demo(output):
    with TemporaryDirectory() as work:
        root = Path(work)
        spec = root/"issue.json"
        write(spec, dict(edition="虛構練習",compare="兩個地方怎麼說「開到幾點」",
                         intro="這兩段是為試用撰寫的虛構內容，可以從原句比較營業時間的說法。",
                         items=[write_story(root,i,s) for i,s in enumerate(STORIES)]))
        settings = parser()
        settings.set_defaults(issue=spec,local=root,cache=root/"cache",output=output)
        return compile_issue(settings.parse_args([]))


if __name__ == "__main__":
    import argparse
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--output",type=Path,default=BASE/"demo")
    build_demo(args.parse_args().output)
