// Enumerate the two-module core pass. The same inputs drive the loader.
module replay {
  import reload(FIXES = Set("early", "atomic")).* from "./model"

  action drive(first: str, second: str): bool =
    if (pc == IDLE) request(false)
    else advance(if (pc == CORE1) first else if (pc == CORE2) second else "none")

  action success = drive("none", "none")
  action failFirst = drive("exec", "none")
  action failSecond = drive("none", "exec")
  action failBoth = drive("exec", "exec")
  action compileError = drive("compile", "none")
}
