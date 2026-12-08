#!/usr/bin/env python3
"""Adds the frame clock worker to Meteor. Run from the Nightfall repository root.

- meteor/src/frame_clock.rs: the worker (see the comment at its top).
- main.rs: `--frame-clock` runs the worker and nothing else.
- proxy.rs: records which headset is streaming, for the worker to subscribe to.
"""
import os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def swap(path, old, new):
    text = open(path, encoding="utf-8").read()
    if text.count(old) != 1:
        sys.exit(f"{path}: expected exactly one match for {old[:60]!r}, found {text.count(old)}")
    open(path, "w", encoding="utf-8", newline="").write(text.replace(old, new))


shutil.copyfile(os.path.join(HERE, "meteor", "frame_clock.rs"), "meteor/src/frame_clock.rs")

swap("meteor/src/main.rs", "mod firewall;\n", "mod firewall;\nmod frame_clock;\n")
swap("meteor/src/main.rs",
     '    #[cfg(windows)]\n    if args.get(1).is_some_and(|arg| arg == "--pcvr-games") {\n',
     '    #[cfg(windows)]\n    if args.get(1).is_some_and(|arg| arg == "--frame-clock") {\n'
     '        std::process::exit(frame_clock::run());\n    }\n'
     '    #[cfg(windows)]\n    if args.get(1).is_some_and(|arg| arg == "--pcvr-games") {\n')

swap("meteor/src/proxy.rs",
     "            if streaming {\n                *clients.entry(ip).or_insert(0) += 1;\n"
     "            } else if let Some(open) = clients.get_mut(&ip) {\n                *open -= 1;\n"
     "                if *open == 0 {\n                    clients.remove(&ip);\n                }\n",
     "            if streaming {\n                *clients.entry(ip).or_insert(0) += 1;\n"
     "                crate::frame_clock::note_client(ip, true);\n"
     "            } else if let Some(open) = clients.get_mut(&ip) {\n                *open -= 1;\n"
     "                if *open == 0 {\n                    clients.remove(&ip);\n"
     "                    crate::frame_clock::note_client(ip, false);\n                }\n")
print("Meteor frame clock change applied.")
