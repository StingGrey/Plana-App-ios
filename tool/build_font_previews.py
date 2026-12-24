"""从固定版本完整字体生成离线样字。依赖 fonttools 4.61.1，仓库根目录执行。
完整字体与 app_fonts.dart 中下载版本一致。也可传入已下载的源文件目录。
"""
from io import BytesIO
from pathlib import Path
import subprocess
import sys

from fontTools import subset
from fontTools.ttLib import TTFont

REV = 'f8df8b9dd9826e293f97237831f35cda919f0c56'
OUT = Path('assets/fonts/previews')
CHINESE = ['KNMaiyuan.ttf', 'ChildFunSans.ttf', 'ZCOOLKuaiLe.ttf', 'BlackSugarPlumCandy.ttf']
ENGLISH = ['OpenDyslexic.otf', 'Grandstander.ttf', 'Itim.ttf', 'DynaPuff.ttf']


def make_preview(i, source):
    sample = '草莓布丁和热奶茶' if source in CHINESE else 'Berry pudding'
    if source == 'OpenDyslexic.otf':
        # REV 中是 0.990。仓库保留 2.001 原件供生成和测试，不打进应用。
        data = (Path('assets/fonts') / source).read_bytes()
    elif len(sys.argv) > 1:
        data = (Path(sys.argv[1]) / source).read_bytes()
    else:
        data = subprocess.check_output(['git', 'show', f'{REV}:assets/fonts/{source}'])
    font = TTFont(BytesIO(data), recalcTimestamp=False)
    options = subset.Options()
    options.name_IDs = [0, 2, 5, 8, 9, 11, 12, 13, 14, 17]
    cutter = subset.Subsetter(options)
    cutter.populate(text=sample)
    cutter.subset(font)
    # 子集使用独立名称，避开 OFL 保留字体名及完整字库的注册名。
    family = f'PlanaSample{i:02d}'
    for tag in [1, 3, 4, 6, 16]:
        font['name'].setName(family, tag, 3, 1, 0x409)
    if 'CFF ' in font:
        cff = font['CFF '].cff
        cff.fontNames[0] = family
        cff.topDictIndex[0].FamilyName = family
        cff.topDictIndex[0].FullName = family
    output = OUT / (family + Path(source).suffix)
    font.save(output)
    assert set(TTFont(output).getBestCmap()) == set(map(ord, sample))
    print(f'{source} -> {output} ({output.stat().st_size} bytes)')


if __name__ == '__main__':
    OUT.mkdir(exist_ok=True)
    for index, name in enumerate(CHINESE + ENGLISH, 1):
        make_preview(index, name)
