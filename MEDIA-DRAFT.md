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
> nothing is programmed and there is no board yet. But the inference
> is real, and it runs on the actual Piranha RTL — the cluster and
> tile Verilog from the Piranha repo, 4 tiles, driven through the
> real 256-bit descriptor port. The model is tiny, chosen to be the
> smallest thing that generates recognisable text: 8,016 parameters,
> a byte-level context MLP, FP4 weights and FP8 activations (the
> tile-native formats), 4,256 bytes on the SD card, trained
> quantisation-aware on a small hand-written corpus. It memorises a
> small world. It is not a general LLM, and we are not claiming one.
>
> The simulation chatbot session, typed over a simulated PS/2
> keyboard and read back from the framebuffer:
>
> ```
> BAREMETALMIND - NO CPU, NO OS
> > hello
> hello jeff.
> > capital of wales
> cardiff.
> > count to three
> one two three.
> > what are you
> i am baremetalmind a tiny model.
> [timer] reminder: stretch
> [memory] wrote gen 2
> >
> T+0004s
> ```
>
> Every answer was generated token by token by the tiles: 22
> descriptors per token, 684 cycles per token measured in simulation.
> On the reminder tick the board wrote its first memory entry:
>
> ```
> # BareMetalMind memory
>
> - T+0004s first session: hello / capital of wales / count to three / what are you
> - reminder: stretch
> - board: no CPU, no OS; tiny model on Piranha tiles in simulation
> ```
>
> Simulation keeps earning its keep: this run found a
> declaration-order bug in our own Piranha cluster RTL that stopped
> it elaborating, and a framebuffer collision that dropped chat
> characters when the timer wrote its status line. Both fixed.
>
> Next: the Tang Mega board, DDR3, and a model with more than a
> small world in it, through the same descriptor interface. Network
> later: boards exchanging inference packets, no TCP/IP stack because
> there is no CPU to run one.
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
> 2/ Inside: actual Piranha RTL — cluster + 4 tiles, real 256-bit
> descriptors. The model is tiny by design: 8,016 parameters, FP4
> weights, FP8 activations, 4,256 bytes on the card. Smallest thing
> that generates recognisable text.
>
> 3/ Simulation chatbot session, PS/2 in, framebuffer out, answers
> generated token by token on the tiles:
>
> > hello
> hello jeff.
> > capital of wales
> cardiff.
> > what are you
> i am baremetalmind a tiny model.
> [timer] reminder: stretch
>
> 4/ 22 descriptors/token, 684 cycles/token measured in sim. It also
> keeps a self-organised Markdown memory on the SD card, A/B
> generations plus append log, first entry written on the reminder
> tick and read back verified.
>
> 5/ Honest status: Verilog simulation only, nothing programmed, tiny
> memorised model — not a general LLM. Next: Tang Mega, DDR3, bigger
> model, same descriptors. https://github.com/hipparchus2000/BareMetalMind
> — LenaOS Team
