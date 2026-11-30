# Images

The pictures the README shows, where they came from and how to make them again.
House rules: [MBanucu/phone-link-proxy#141](https://github.com/MBanucu/phone-link-proxy/issues/141).

| file | alt text | provenance |
|---|---|---|
| `tui-prompt.png` | The Freebuff TUI in Termux: the block-letter Freebuff banner, a notice saying it may use data for AI training, the prompt "Enter a coding task or / for commands", and a footer naming the model | screenstream 0.5.1, frame 0 of run `fb-run2`, 2026-11-30, Blackview XPLORE 2 (Android 15, DokeOS 4.2). Freebuff was started from Termux's own `$PREFIX/bin/freebuff`, a project folder was picked and **no message was sent** — the picture is the session's opening screen, so no account, key or model round trip is in it. Two crops of that one frame (banner and notice; prompt and footer) joined with a 10 px gap; the empty middle, the Termux extra-keys row, the soft keyboard and the status bar are outside the crops. The banner's top is clipped by the terminal as Termux draws it. 720x527, 88 KB. |

## How the hero was made

One command in Termux, one key to dismiss the keyboard, then the recorder:

```console
$ freebuff                        # in Termux, pick a folder, press Open
$ capture start --dir run --ui    # screenstream 0.5.1
$ capture event freebuff:prompt
$ capture stop --dir run
$ capture frames --dir run --event freebuff:prompt --out frames
```

The frame is the session before the first message: the banner, the notice box
the CLI prints, the prompt and the footer naming the model and its mode. The
empty middle of an 1600-pixel-tall terminal is cropped out rather than scaled
away, which is why the two halves are stacked.

## Not pictured

The installer output that names the glibc-runner path and the shim, and the
companion app's consent and check screens, are the issue's supporting pictures
and are left for a follow-up: the installer path is covered by
`test/installer-test.sh`, and the app screens belong beside the F-Droid section
once its listing text is final.
