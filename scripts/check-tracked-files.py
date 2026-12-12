#!/usr/bin/python3
"""録音データ・試験の DB・秘密情報のファイルが、Git の管理に入っていないことの検査（SEC-SUP-04・05）。

1. リポジトリ直下の .gitignore が、インデックスに通常のファイル（mode 100644・100755）としてあり、必須の行がある
   （シンボリックリンク〈120000〉の .gitignore は git が規則として読まないので、blob の中身によらず違反にする）
2. どの .gitignore にも、除外を取り消す行（! で始まる行）がない
3. インデックス（追跡しているファイルと、ステージしたファイル）に、必須の行が除外する対象のファイルがない
   （git add --force は .gitignore を越えるので、インデックスの側も調べる）

1・2 は、インデックスにある .gitignore の内容で判定する（作業ツリーの内容ではない。コミット前の検査で、ステージしていない
.gitignore の変更に合格を左右させない）。追跡しているパス・mode・blob の ID は、1 回の git ls-files -s の結果（1 つのスナップショット）
から取り、.gitignore の内容はその blob の ID で読む（取得の間にインデックスが変わっても、パスの一覧と読む内容を食い違わせない）。追跡していない入れ子の .gitignore（それ自身が無視されたものを含む）は、インデックスに内容がないが
git add の対象を変えうるので、2 だけを作業ツリーの内容で判定する。
git の環境のうち、別のリポジトリを指しうる変数（GIT_DIR など）と、パスの指定の解釈を変える変数（GIT_LITERAL_PATHSPECS など）は
外す。GIT_INDEX_FILE は残す（部分的なコミットのフックと check.sh --staged が、検査するインデックスをこの変数で渡すため）。
置き換えのオブジェクト（git replace）は使わない（--no-replace-objects。インデックスが指す元の blob を読む）。

使い方: scripts/check-tracked-files.py [--root <リポジトリ>]
--root はリポジトリの起点（git rev-parse --show-toplevel）でなければならない（下位のディレクトリを渡すと、ls-files がその下だけを
返し、残りを検査しないまま合格にしうる）。起点でなければ終了コード 2
終了コード: 0 = 問題なし / 1 = 違反あり / 2 = 読めない（読めないものを合格にしない）
"""
import argparse
import fnmatch
import os
import stat
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, NamedTuple

ROOT = Path(__file__).resolve().parent.parent

# .gitignore に必ず置く行 → 理由。末尾が / の行はディレクトリ（先頭も / ならリポジトリ直下だけ）、それ以外はファイル名の型
REQUIRED_IGNORE_LINES: Dict[str, str] = {
    "*.wav": "録音データ",
    "*.m4a": "録音データ",
    "*.caf": "録音データ",
    "*.zip": "書き出したアーカイブ",
    "*.sqlite": "試験で作った DB",
    "*.sqlite-wal": "試験で作った DB",
    "*.sqlite-shm": "試験で作った DB",
    ".env": "秘密情報",
    ".env.*": "秘密情報",
    "xcuserdata/": "個人の Xcode 設定",
    "DerivedData/": "ビルドの成果物",
    ".build/": "ビルドの成果物",
    # build はリポジトリ直下だけ（下位の build という名前のディレクトリは追跡して検査する。.gitignore の注記と同じ）
    "/build/": "ビルドの成果物",
    # テストの結果のバンドル（添付・ログ・画面の記録を含みうる）。ディレクトリなので、パスのどの階層の名前にも当てはめる
    "*.xcresult": "テストの結果",
}


# 外から引き継いだ場合に、--root と別のリポジトリ・オブジェクトの置き場所を git に選ばせる変数（setup.sh と同じ考え方）。
# GIT_INDEX_FILE は外さない（検査するインデックスを呼び出し側が渡すため）
REPOSITORY_LOCATION_VARIABLES = (
    "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
)

# 外から引き継いだ場合に、パスの指定（:(glob)**/.gitignore・-- の後の名前）の解釈を変える変数。
# GIT_LITERAL_PATHSPECS は :(glob) の指定を名前そのものとして読ませ、入れ子の .gitignore を見落とさせる
PATHSPEC_VARIABLES = ("GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS")


class Unreadable(Exception):
    """Git の管理下でない・コマンドが失敗したなど、検査そのものができない。"""


def git_env() -> Dict[str, str]:
    """リポジトリの場所を指す変数とパスの指定の解釈を変える変数を除いた環境。git には --root からリポジトリを探させる。"""
    removed = REPOSITORY_LOCATION_VARIABLES + PATHSPEC_VARIABLES
    return {key: value for key, value in os.environ.items() if key not in removed}


def git(root: Path, *arguments: str) -> bytes:
    # 置き換えのオブジェクト（refs/replace/）で、インデックスの blob を別の内容に見せかけさせない
    command = ["git", "--no-replace-objects", "-C", str(root), *arguments]
    try:
        result = subprocess.run(command, capture_output=True, env=git_env())
    except OSError as error:
        # git を起動できない（PATH にない・実行できないなど）も、読めないものとして扱う（終了コード 2）
        raise Unreadable(f"git を起動できない（git {' '.join(arguments)}）: {error}") from error
    if result.returncode != 0:
        raise Unreadable(result.stderr.decode("utf-8", "replace").strip())
    return result.stdout


def git_paths(root: Path, *arguments: str) -> List[str]:
    """git ls-files の結果を返す。区切りは NUL（空白・日本語を含む名前をそのまま受け取るため）。"""
    output = git(root, "ls-files", "-z", *arguments)
    return [name for name in output.decode("utf-8", "surrogateescape").split("\0") if name]


def meaningful_lines(text: str) -> List[str]:
    """コメントと空行を除いた行を返す。git と同じく LF だけで区切り、行末の CR を 1 つと末尾の空白（U+0020）だけを除く。

    splitlines は U+2028・U+0085・U+000C なども区切りにするので使わない（「# 注記<U+2028>*.wav」のコメントの中から
    必須の行を拾わない）。タブなどほかの空白も、git が残すので除かない（「*.wav<TAB>」を *.wav の行と見なさない）。
    先頭の UTF-8 の BOM は、git と同じく 1 つだけ除く（「<BOM>!*.wav」を取り消しの行として読む）。途中の BOM は残す。
    """
    if text.startswith("\ufeff"):
        text = text[1:]
    lines = [line[:-1] if line.endswith("\r") else line for line in text.split("\n")]
    lines = [line.rstrip(" ") for line in lines]
    return [line for line in lines if line and not line.startswith("#")]


class IndexEntry(NamedTuple):
    """インデックスの 1 項目（ls-files -s の「mode SP blob SP stage TAB 名前」）。"""
    mode: str
    blob: str
    stage: str
    path: str


def index_snapshot(root: Path) -> List[IndexEntry]:
    """インデックスの全項目を 1 回の ls-files -s で取得する（競合中は、同じ名前がステージの番号ごとに複数ある）。"""
    output = git(root, "ls-files", "-s", "-z", "--cached").decode("utf-8", "surrogateescape")
    entries = []
    for entry in output.split("\0"):
        if not entry:
            continue
        head, separator, path = entry.partition("\t")
        fields = head.split(" ")
        if not separator or not path or len(fields) != 3:
            raise Unreadable(f"インデックスの項目を読めない（{entry!r}）")
        entries.append(IndexEntry(fields[0], fields[1], fields[2], path))
    return entries


def indexed_lines(root: Path, entries: List[IndexEntry]) -> List[str]:
    """スナップショットの blob の ID で読んだ内容（ステージした内容）の行。cat-file はフィルタ（textconv など）を通さない
    blob のバイト列を返す。競合中（ステージの番号が 0 でない項目がある）の名前は、内容を 1 つに決められないので読めないものとする。"""
    name = entries[0].path
    if len(entries) != 1 or entries[0].stage != "0":
        raise Unreadable(f"{name}: インデックスで競合している（ステージ 0 の内容がない）")
    try:
        text = git(root, "cat-file", "blob", entries[0].blob).decode("utf-8")
    except UnicodeDecodeError as error:
        raise Unreadable(f"{name}（インデックス）: {error}") from error
    return meaningful_lines(text)


def working_lines(path: Path) -> List[str]:
    """作業ツリーのファイルの行（追跡していない .gitignore だけに使う）。改行は変換せずに読む（git と同じく、単独の CR を
    行の区切りにしない。「# 注<CR>!*.wav」は 1 行のコメント）。行末の CRLF は meaningful_lines が扱う"""
    try:
        with path.open(encoding="utf-8", newline="") as handle:
            text = handle.read()
    except (OSError, UnicodeDecodeError) as error:
        raise Unreadable(f"{path}: {error}") from error
    return meaningful_lines(text)


def excluded_by(name: str) -> str:
    """そのパスを除外するはずの必須の行を返す（当てはまらなければ空文字列）。名前は大文字と小文字を区別しない
    （ファイル名の型も、ディレクトリの型も。BUILD/・XCUSERDATA/ も除外の対象）。
    ファイル名の型（*.wav・.env など）は、git と同じくパスのどの階層の名前にも当てはめる（rec.wav/ の下のファイルも除外の対象）。
    /build/ はリポジトリ直下の名前にだけ当てはめる。"""
    parts = [part.lower() for part in name.split("/")]
    for pattern in REQUIRED_IGNORE_LINES:
        lowered = pattern.lower()
        if lowered.startswith("/") and lowered.endswith("/"):
            if len(parts) > 1 and parts[0] == lowered[1:-1]:
                return pattern
        elif lowered.endswith("/"):
            if lowered[:-1] in parts[:-1]:
                return pattern
        elif any(fnmatch.fnmatchcase(part, lowered) for part in parts):
            return pattern
    return ""


def is_regular_file(path: Path) -> bool:
    """リンクをたどらずに、通常のファイルか。ないファイルは偽。"""
    try:
        return stat.S_ISREG(os.lstat(path).st_mode)
    except FileNotFoundError:
        return False
    except OSError as error:
        raise Unreadable(f"{path}: {error}") from error


def require_top_level(root: Path) -> None:
    """root がリポジトリの起点（git rev-parse --show-toplevel）であること。下位のディレクトリでは ls-files がその下だけを返し、
    残りを検査しないまま合格にしうるので拒否する。"""
    # git が足す末尾の改行 1 つだけを除く（strip は名前の末尾の空白まで消し、別のディレクトリを指しうる）
    output = git(root, "rev-parse", "--show-toplevel").decode("utf-8", "surrogateescape")
    output = output[:-1] if output.endswith("\n") else output
    if not output:
        raise Unreadable(f"{root}: リポジトリの起点を取得できない")
    try:
        top = Path(output).resolve()
    except (OSError, RuntimeError) as error:
        raise Unreadable(f"{output}: パスを解決できない: {error!r}") from error
    if top != root:
        raise Unreadable(f"--root（{root}）がリポジトリの起点（{top}）でない")


def check(root: Path) -> List[str]:
    errors: List[str] = []
    snapshot = index_snapshot(root)
    by_path: Dict[str, List[IndexEntry]] = {}
    for entry in snapshot:
        by_path.setdefault(entry.path, []).append(entry)
    tracked = list(by_path)
    patterns = ("--", ".gitignore", ":(glob)**/.gitignore")
    # 追跡している .gitignore（どの階層でも）。スナップショットから選ぶ（ls-files の --cached と patterns の指定と同じ集合）
    indexed = sorted(name for name in by_path if name.rsplit("/", 1)[-1] == ".gitignore")
    if ".gitignore" not in indexed:
        if (root / ".gitignore").is_file():
            errors.append("[SEC-SUP-04] .gitignore がインデックスにない（追跡していない .gitignore はコミットに入らない。git add .gitignore）")
        else:
            errors.append("[SEC-SUP-04] .gitignore がない")
    elif any(entry.mode != "100644" and entry.mode != "100755" for entry in by_path[".gitignore"]):
        # シンボリックリンク（120000）の .gitignore は、git が規則として読まない（blob はリンク先のパスの文字列）。
        # blob の中身に必須の行を並べても除外は効かないので、行を読む前に拒否する
        errors.append("[SEC-SUP-04] .gitignore が通常のファイルとしてインデックスにない（シンボリックリンクなど。git は規則を読まない）")
    else:
        present = set(indexed_lines(root, by_path[".gitignore"]))
        for pattern, reason in REQUIRED_IGNORE_LINES.items():
            if pattern not in present:
                errors.append(f"[SEC-SUP-04] .gitignore に {pattern} の行がない（{reason}。インデックスの内容で判定）")
    # 取り消しの行: 追跡している .gitignore はインデックスの内容（作業ツリーから消したものも含む）、
    # 追跡していない .gitignore は作業ツリーの内容で判定する
    # 追跡していない .gitignore には、それ自身が無視されているもの（「.gitignore」の行を持つものなど）も含める。
    # git は無視された .gitignore の規則も使うので、取り消しの行を見落とさない。--directory で、無視されたディレクトリは
    # 中に降りずに「名前/」の 1 行にする（.tools・.build などを辿らない。git は無視されたディレクトリの .gitignore を読まない）
    ignored = [name for name in git_paths(root, "--others", "--ignored", "--exclude-standard", "--directory", *patterns)
               if not name.endswith("/") and name.rsplit("/", 1)[-1] == ".gitignore"]
    untracked = sorted((set(git_paths(root, "--others", "--exclude-standard", *patterns)) | set(ignored)) - set(indexed))
    sources = [(name, indexed_lines(root, by_path[name])) for name in indexed]
    # 追跡していないものは、リンクをたどらずに通常のファイルであるものだけを読む（git はシンボリックリンクの .gitignore を
    # 規則として読まない。リンク先の内容で判定しない）
    sources += [(name, working_lines(root / name)) for name in untracked if is_regular_file(root / name)]
    for name, lines in sources:
        for line in lines:
            if line.startswith("!"):
                errors.append(f"[SEC-SUP-04] {name}: 除外を取り消す行（{line}）を置かない")
    for name in tracked:
        pattern = excluded_by(name)
        if pattern:
            errors.append(f"[SEC-SUP-04] {name}: Git の管理に入れない（{REQUIRED_IGNORE_LINES[pattern]}。{pattern}）")
    if not errors:
        print(f"OK: .gitignore の必須の行 {len(REQUIRED_IGNORE_LINES)} 件があり、追跡している {len(tracked)} 件に録音データ・DB・秘密情報のファイルなし")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description="録音データ・試験の DB・秘密情報のファイルが Git の管理に入っていないことの検査")
    parser.add_argument("--root", type=Path, default=ROOT)
    arguments = parser.parse_args()
    try:
        root = arguments.root.resolve()
        require_top_level(root)
        errors = check(root)
    except Unreadable as error:
        print(f"NG: リポジトリを読めない: {error}", file=sys.stderr)
        return 2
    for message in errors:
        print(f"NG: {message}")
    if errors:
        print(f"NG: 追跡するファイルの違反 {len(errors)} 件")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
