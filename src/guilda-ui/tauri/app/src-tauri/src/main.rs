// SPDX-License-Identifier: GPL-3.0-or-later
// No console window on Windows in release builds.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    guilda_chat_lib::run()
}
