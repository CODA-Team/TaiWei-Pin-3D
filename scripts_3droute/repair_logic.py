"""Verify combinational Liberty pin permutations during joint GR repair."""

from collections import Counter
import re


_PORT = re.compile(r"[A-Za-z_][A-Za-z0-9_.\[\]]*")
_TOKENS = re.compile(_PORT.pattern + r"|\S")  # Retain unknown tokens for rejection.
_PRECEDENCE = {"+": 1, "|": 1, "*": 2, "&": 2, "^": 3}


def _table(function, values, mask):
    """Evaluate one output on all assignments using one bit per truth-table row."""
    tokens = iter(_TOKENS.findall(function))
    token = next(tokens, None)

    def take():
        nonlocal token
        current, token = token, next(tokens, None)
        return current

    def term():
        prefix = token == "!"
        if prefix:
            take()
        name = take()
        if name == "(":
            value = expression()
            if take() != ")":
                raise ValueError("Unclosed Liberty expression")
        elif name in ("0", "1"):
            value = mask if name == "1" else 0
        elif name and _PORT.fullmatch(name):
            value = values[name]
        else:
            raise ValueError("Expected a Liberty operand")
        if not prefix and token == "'":
            take()
            return value ^ mask
        return value ^ mask if prefix else value

    def expression(level=1):
        # OpenSTA LibExprParse.yy groups adjacent terms before explicit XOR,
        # AND and OR operators (in decreasing order of precedence).
        value = term()
        while token in ("(", "!", "0", "1") or (token and _PORT.fullmatch(token)):
            value &= term()
        while _PRECEDENCE.get(token, 0) >= level:
            op = take()
            rhs = expression(_PRECEDENCE[op] + 1)
            if op == "^":
                value ^= rhs
            elif op in ("&", "*"):
                value &= rhs
            else:
                value |= rhs
        return value

    result = expression()
    if token is not None:
        raise ValueError("Trailing Liberty expression tokens")
    return result


def equivalent_inputs(signature, before, after) -> bool:
    """Compare input pin -> upstream identity maps for every output of a cell.

    Repeated connections share one variable. Only scalar combinational cells
    with at most 16 independent inputs are supported. Fail closed otherwise.
    """
    inputs = {pin for pin, spec in signature.items() if spec == ("input", "")}
    outputs = [fn for role, fn in signature.values() if role == "output"]
    if (not outputs or not all(isinstance(fn, str) for fn in outputs)
            or len(inputs) + len(outputs) != len(signature)
            or inputs != before.keys() or inputs != after.keys()
            or Counter(before.values()) != Counter(after.values())):
        return False
    sources = dict.fromkeys(before.values())
    if None in sources or len(sources) > 16:
        return False
    # Each successive column alternates runs of 1, 2, 4, ... identical bits.
    mask = (1 << (1 << len(sources))) - 1
    for i, source in enumerate(sources):
        sources[source] = mask // ((1 << (1 << i)) + 1)
    old, new = ({pin: sources[net] for pin, net in wiring.items()} for wiring in (before, after))
    try:
        return all(_table(fn, old, mask) == _table(fn, new, mask) for fn in outputs)
    except (KeyError, ValueError, RecursionError):
        return False
