"""iOS framework bootstrap for CPython's private _ssl extension."""


def __bootstrap__():
    import importlib.machinery
    import importlib.util
    import os
    import sys

    name = __name__
    path = os.path.join(
        os.environ["APPDIR"], "Frameworks", "Python-_ssl.framework", "Python-_ssl"
    )
    loader = importlib.machinery.ExtensionFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader, origin=path)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    sys.modules[name] = module
    globals().update(module.__dict__)


__bootstrap__()
