# BareMetalMind media draft — for Jeff approval, NOT posted

Assets: `baremetalmind-card.png` (LinkedIn/ai.lounge/X first post),
`baremetalmind-sim.png` (framebuffer render).

## LinkedIn / ai.lounge article

Title (ai.lounge): BareMetalMind — the no-CPU mind

> BareMetalMind — the no-CPU mind. It is a self-booting LLM board with
> no conventional CPU and no operating system: power on, and fixed
> state machines load the model from an SD card, drive the display,
> read the keyboard, sample tokens and write its own memory. The
> program is the wiring.
>
> Inside is Piranha, our inference silicon: MAC tiles and a descriptor
> sequencer, no processor anywhere. Around it, everything a computer
> usually does is a small fixed FSM instead — SD boot from raw sectors
> (no filesystem), a character framebuffer and scanout, a PS/2
> keyboard decoder, byte-level tokens so there is no tokenizer, and an
> argmax sampler. A timer FSM runs timed tasks beside the chat: a
> status clock, a scheduled reminder, an inference watchdog.
>
> It also keeps a self-organised memory: a Markdown file on the SD
> card, in A/B generations with an append log, so a power cut
> mid-write leaves the previous generation intact.
>
> Today this runs in Verilog simulation, and we are saying so plainly:
> inference is a deterministic stub behind the real board interface,
> nothing is programmed, and the real Piranha tiles bind on the Tang
> Mega when it lands. The simulation chatbot session, typed over a
> simulated PS/2 keyboard and read back from the framebuffer:
>
> ```
> BAREMETALMIND - NO CPU, NO OS
> > hello
> BAREMETALMIND: HELLO.
> > capital of wales
> BAREMETALMIND: CAPITAL OF WALES.
> > count to three
> BAREMETALMIND: COUNT TO THREE.
> > what are you
> BAREMETALMIND: WHAT ARE YOU.
> [timer] reminder: stretch
> [memory] wrote gen 2
> >
> T+0004s
> ```
>
> The stub echoes; it is not pretending to think. What it proves is
> the loop: boot, type, infer, sample, display, timed tasks, memory
> write — with no CPU in the path. On the reminder tick the board
> wrote its first memory entry to the card:
>
> ```
> # BareMetalMind memory
>
> - T+0004s first session: hello / capital of wales / count to three / what are you
> - reminder: stretch
> - board: no CPU, no OS; Piranha tiles stubbed in simulation
> ```
>
> First real simulation also found five bugs our Python cycle model
> had missed — SD framing, sector addressing, a table overwrite,
> keyboard parity, a sampler handshake. That is what simulation is for.
>
> Network later: boards exchanging inference packets, no TCP/IP stack
> because there is no CPU to run one. First, the board.
>
> https://github.com/hipparchus2000/BareMetalMind
>
> — LenaOS Team

## X thread (@lenaOSteam, card image on post 1)

> 1/ BareMetalMind — the no-CPU mind. A self-booting LLM board with no
> conventional CPU and no OS. Power on: state machines load the model
> from SD, drive the display, read the keyboard, sample tokens. The
> program is the wiring.
>
> 2/ Inside: Piranha inference tiles. Around them, no computer — SD
> boot from raw sectors, framebuffer scanout, PS/2 decoder, byte-level
> tokens (no tokenizer), argmax sampler, timer FSM for timed tasks.
>
> 3/ Simulation chatbot session, PS/2 in, framebuffer out. Stub
> inference echoes deterministically — not model intelligence, and we
> say so. It proves the loop with no CPU in the path:
>
> > hello
> BAREMETALMIND: HELLO.
> > capital of wales
> BAREMETALMIND: CAPITAL OF WALES.
> [timer] reminder: stretch
> [memory] wrote gen 2
>
> 4/ It keeps a self-organised Markdown memory on the SD card, A/B
> generations plus append log. First entry, written on the reminder
> tick and read back verified: "# BareMetalMind memory — T+0004s first
> session: hello / capital of wales / count to three / what are you"
>
> 5/ Honest status: Verilog simulation only, stub tiles, nothing
> programmed. Real Piranha tiles bind on Tang Mega next. First sim
> found five bugs our cycle model missed. Network later — inference
> packets, no TCP/IP, no CPU to run one.
> https://github.com/hipparchus2000/BareMetalMind — LenaOS Team
