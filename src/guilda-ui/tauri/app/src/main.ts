// SPDX-License-Identifier: GPL-3.0-or-later
import { mount } from "svelte";
import App from "./App.svelte";
import { Chat } from "./lib/chat.svelte";
import { tauriBridge } from "./lib/tauri";
import "./app.css";

const chat = new Chat(tauriBridge);
mount(App, { target: document.getElementById("app")!, props: { chat } });
void chat.start();
