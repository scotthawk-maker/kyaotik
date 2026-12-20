"""Old name of tools/kyaotik_stdio_bridge.py, kept so existing commands still work. Use the new name."""
import os, runpy, sys
sys.argv[0] = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kyaotik_stdio_bridge.py")
runpy.run_path(sys.argv[0], run_name="__main__")
