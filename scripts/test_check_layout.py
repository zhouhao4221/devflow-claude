#!/usr/bin/env python3
"""check-layout.py 的单测：python3 scripts/test_check_layout.py"""
import importlib.util
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("check_layout", os.path.join(HERE, "check-layout.py"))
layout = importlib.util.module_from_spec(spec)
spec.loader.exec_module(layout)


class BroadBashRules(unittest.TestCase):
    def test_write_capable_rules_reported(self):
        for r in ("gh:*", "gh api:*", "gh pr:*", "gh pr merge:*", "gh auth status:*", "curl:*", "tea:*", "ssh:*",
                  "rm:*", "find:*", "bash:*", "git:*", "git push:*", "claude plugin update:*"):
            self.assertEqual(layout.broad_bash_rules("rd/pr", f"Read, Bash({r}), Agent"), [f"Bash({r})"])
        self.assertEqual(layout.broad_bash_rules("rd/pr", "Read, Bash, Agent"), ["Bash"])

    def test_readonly_and_frozen_pass(self):
        self.assertEqual(layout.broad_bash_rules("rd/pr", "Bash(gh pr view:*), Bash(gh auth status)"), [])
        self.assertEqual(layout.broad_bash_rules("rd/commit", "Bash(git:*)"), [])


class MergedBashRules(unittest.TestCase):
    def test_merged_rule_reported(self):
        self.assertEqual(layout.merged_bash_rules("Read, Bash(git:*, gh:*), Agent"), ["Bash(git:*, gh:*)"])

    def test_split_rules_pass(self):
        for ok in ("Read, Bash(git log:*), Bash(gh:*), Agent", "Read, Bash, Agent", "",
                   'Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/x.sh":*), Read'):
            self.assertEqual(layout.merged_bash_rules(ok), [], ok)

    def test_wired_into_check_commands(self):
        root = layout.ROOT
        with tempfile.TemporaryDirectory() as tmp:
            cdir = os.path.join(tmp, "plugins", "demo", "commands")
            os.makedirs(cdir)
            for name, rule in (("bad", "Bash(git:*, gh:*)"), ("good", "Bash(gh pr view:*), Bash(gh auth status)")):
                with open(os.path.join(cdir, name + ".md"), "w", encoding="utf-8") as f:
                    f.write(f"---\ndescription: d\nallowed-tools: {rule}\n---\nx\n")
            layout.ROOT = tmp
            try:
                bad, commands = layout.check_commands(["demo"])
            finally:
                layout.ROOT = root
        self.assertEqual(len(bad), 1)
        self.assertIn("demo/commands/bad.md", bad[0])
        self.assertEqual(commands, ["demo/bad", "demo/good"])


if __name__ == "__main__":
    unittest.main()
