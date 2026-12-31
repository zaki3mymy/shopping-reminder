"""ミューテーションテストのときだけ読み込む pytest のプラグイン（pyproject.toml の [tool.mutmut] を参照）

アプリは Lambda の zip と同じく `from config import Config` のように import するので、関数の `__module__` は
`config` になる。mutmut は、ファイルのパスから決めた `shopping_reminder.config` と `__module__` を比べて、
どの変更を有効にするかを決めるため、そのままでは変更が1つも効かない。
import する名前は変えずに、モジュールの `__name__` だけを mutmut が期待する名前にする。
"""

import sys
from importlib.abc import MetaPathFinder
from importlib.machinery import ModuleSpec, SourceFileLoader
from importlib.util import spec_from_file_location
from pathlib import Path
from types import ModuleType

# mutmut は、変更を入れたコードを mutants/ に置き、そこを作業ディレクトリにしてテストを動かす
PACKAGE_DIR = Path("src/shopping_reminder").resolve()


class _Loader(SourceFileLoader):
    def exec_module(self, module: ModuleType) -> None:
        code = self.get_code(self.name)
        assert code is not None
        module.__name__ = f"{PACKAGE_DIR.name}.{self.name}"
        exec(code, module.__dict__)  # noqa: S102  import と同じことをするだけ


class _Finder(MetaPathFinder):
    def find_spec(
        self, fullname: str, path: object, target: ModuleType | None = None
    ) -> ModuleSpec | None:
        file = PACKAGE_DIR / f"{fullname}.py"
        if not file.is_file():
            return None
        return spec_from_file_location(fullname, file, loader=_Loader(fullname, str(file)))


sys.meta_path.insert(0, _Finder())
