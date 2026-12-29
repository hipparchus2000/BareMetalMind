# BareMetalMind bundle — chatbot + server + SD tool (29 Dec 2026)

One download: everything host-side for BareMetalMind (no CPU, no OS
on the board; tiny model in Piranha tiles).
- `chatbot/` — interactive chatbot AND programmatic HTTP server.
  Simulator backend runs the exact FP4xFP8 tile arithmetic, so answers
  match the Verilog: "hello" -> "hello jeff.", "capital of wales" ->
  "cardiff." Tiny memorised-world model, not a general LLM.
- `sd-tool/` — build/write the raw-sector SD card the board loads its
  model from (no FAT). Writing a card erases it.

**Simulator only today**: board still boots BRAM ROM, SD/DDR not yet in
the released bitstream, hardware untested. Python 3.10+ stdlib only,
Windows and Raspberry Pi.

## Chat
Windows: `chat-windows.bat`   Pi/Linux: `./chat-pi.sh`
Demo: `demo-windows.bat` / `./demo-pi.sh`

## Server (programmatic API)
Windows: `serve-windows.bat`   Pi/Linux: `./serve-pi.sh`
Then:
  curl http://127.0.0.1:8766/health
  curl http://127.0.0.1:8766/v1/chat/completions -H "Content-Type: application/json" -d "{\"messages\":[{\"role\":\"user\",\"content\":\"hello\"}]}"
  curl http://127.0.0.1:8766/generate -H "Content-Type: application/json" -d "{\"prompt\":\"capital of wales\"}"
Binds localhost by default. Set BAREMETALMIND_API_KEY to require
Authorization: Bearer <key>. Port 8766 (Piranha bundle uses 8765).

## Model SD card
See sd-tool/START-HERE-WINDOWS.txt or START-HERE-PI.txt.
