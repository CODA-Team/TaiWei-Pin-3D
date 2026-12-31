"""Combinational equivalence at a gate whose input nets were reassigned."""

import unittest

from scripts_3droute.repair_logic import equivalent_inputs


def signature(*functions):
    pins = dict.fromkeys(("A", "B", "C"), ("input", ""))
    pins.update({f"Z{i}": ("output", fn) for i, fn in enumerate(functions)})
    return pins


class RepairLogicTest(unittest.TestCase):
    old = {"A": ("x", "Q"), "B": ("PIN", "y"), "C": ("z", "Y")}
    swap_ab = {**old, "A": old["B"], "B": old["A"]}
    swap_bc = {**old, "B": old["C"], "C": old["B"]}

    def test_equivalent_group_only(self):
        for fn in ("!(C | (A & B))", "(A * B) + (C)", "A B + C",
                   "(A' B')' * C", "(!A + !B)' | C", "(A ^ B) * C"):
            with self.subTest(fn=fn):
                self.assertTrue(equivalent_inputs(signature(fn), self.old, self.swap_ab))
                self.assertFalse(equivalent_inputs(signature(fn), self.old, self.swap_bc))

    def test_liberty_precedence(self):
        # Adjacent terms bind tighter than XOR, explicit AND binds less tightly.
        for fn, ab, bc in (("A B ^ C", True, False), ("A * B ^ C", False, True),
                           ("A + B & C", False, True)):
            with self.subTest(fn=fn):
                self.assertEqual(equivalent_inputs(signature(fn), self.old, self.swap_ab), ab)
                self.assertEqual(equivalent_inputs(signature(fn), self.old, self.swap_bc), bc)

    def test_check_every_output_and_every_input(self):
        both = signature("(A ^ B) ^ C", "A & B | C")
        self.assertTrue(equivalent_inputs(both, self.old, self.swap_ab))
        self.assertFalse(equivalent_inputs(both, self.old, self.swap_bc))
        for wrong in ({"A": 1}, {**self.old, "extra": 1}, {**self.old, "C": "other"}):
            self.assertFalse(equivalent_inputs(signature("0"), self.old, wrong))
        self.assertFalse(equivalent_inputs(signature(), self.old, self.old))

    def test_repeated_inputs_share_a_variable_but_multiplicity_matters(self):
        # Swapping A and B is harmless only when C and D drive the same value.
        cell = {**signature("A B + ((C ^ D) & A)"), "D": ("input", "")}
        for d in ("z", "w"):
            old, swap = dict(A="x", B="y", C="z", D=d), dict(A="y", B="x", C="z", D=d)
            self.assertEqual(equivalent_inputs(cell, old, swap), d == "z")
        self.assertFalse(equivalent_inputs(signature("A | B | C"), dict(A="x", B="x", C="y"),
                                           dict(A="x", B="y", C="y")))

    def test_reject_unknown_syntax_even_with_identical_connections(self):
        for fn in (None, "", "ZZ", "AB", "A B +", "A ?", "A + Z0", "(A", "A)", "A ~ B",
                   "A && B", "A \\x", "A if B else C", "0 | (1 & UNKNOWN)"):
            with self.subTest(fn=fn):
                self.assertFalse(equivalent_inputs(signature(fn), self.old, self.old))

    def test_truth_table_bound_counts_unique_sources(self):
        wiring = {f"A{i}": i for i in range(17)}
        pins = dict.fromkeys(wiring, ("input", ""))
        pins["Z"] = ("output", "A0")
        self.assertFalse(equivalent_inputs(pins, wiring, wiring))
        wiring["A16"] = 0
        self.assertTrue(equivalent_inputs(pins, wiring, wiring))
