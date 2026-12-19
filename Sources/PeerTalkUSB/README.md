# PeerTalkUSB

`PTUSBHub` from [PeerTalk](https://github.com/rsms/peertalk) by Rasmus
Andersson, commit `c75cd68cf5ba682de355161aa84f9d23b0d4d491` (2020-12-19),
MIT license (`LICENSE.txt`). The three files are as they are there
(`peertalk/PTUSBHub.m`, `peertalk/PTPrivate.h`, `peertalk/PTUSBHub.h`, the
last moved into `include/` for Swift Package Manager); nothing in them is
changed.

It talks to usbmuxd, through which a Mac opens TCP connections to a port on
an iPhone or iPad connected by cable. Paperboat Host uses it for wired
connections (`Sources/PaperboatWired`).
