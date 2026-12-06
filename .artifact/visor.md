---
title: Visor
date: 2026-12
status: wip
category: product
tags: [macos]
media:
  - src: open.png
    caption: The panel open under the notch with the demo's sample items, each item's status lights in the column at its left
    alt: A dark translucent panel over a photograph of wooded hills and vineyard rows, headed Activity, 12 active, listing work such as Launch checklist, Fix the checkout bug, Plan the photo upload flow and Add dark mode to settings, each with an icon, a line of detail and a status mark, and a column of small orange, red, yellow and green bars down its left edge
  - src: leds.png
    caption: The closed notch enlarged, with its items lit as groups of three LEDs along its lower edge
    alt: A black notch with flared upper corners on a pale sky, and along its bottom edge groups of three small near-white bars glowing orange, red and yellow, with a dark bar between each group
unconfirmed: [date, category]
---

Visor follows Blacktree Visor, the Quake-style plugin that slid a Terminal.app window down from the top edge of the screen on a hotkey, and anchors the panel to the MacBook notch. The plugin worked by injecting code into Terminal, which current macOS no longer allows, so Visor is a standalone app and none of the original's code carries over. Control-backtick unrolls a dark glass panel from the notch on whichever display the pointer is on, and the panel holds a list of agent activity in which clicking an item opens its source. A shell can sit beside the list; it is hidden by default.

While the panel is closed, the black of the notch extends one point below the hardware, and each item lights three LEDs along that edge by its state: soft gray while it is working, orange when it needs input, red when it has failed, blue when it is idle with something unread. An idle item with nothing unread lights none. Clicking the notch opens the panel, and each LED travels an arc around the notch's top left corner and turns a quarter turn on the way, so that the row along the notch becomes the column of status lights beside the list, left to right becoming top to bottom. A display without a notch gets a stand-in 200 points wide and 4 deep.

Anything that can send HTTP can push items to a port on the Mac, and Visor can also poll a URL, which is how it reads the Multiplexer board. Its own list is served in the format it polls, so one Visor can poll another. Visor is not publicly available.

Swift, with SwiftTerm and Sparkle. 2026.
