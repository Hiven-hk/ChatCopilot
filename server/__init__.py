"""阶段 A 服务端包；将本目录加入 sys.path 以支持扁平模块导入。"""
import os
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)
