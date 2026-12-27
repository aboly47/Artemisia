
# Artemisia

A cutesy little chess engine written in zig.

Artemisia uses negamax with alpha-beta pruning for search, a hand-crafted evaluation, and reaches around 500k nps in most positions.

It's a work in progress. 😭

## Features

**Search**
 
- Negamax with alpha-beta pruning and principal variation search
- Iterative deepening with aspiration windows
- Quiescence search with delta pruning
- Move ordering: TT move, promotions, captures (MVV-LVA), killers, history
- Late move reductions and check extensions
- Transposition table with configurable size
- Repetition and fifty-move rule detection
 
**Evaluation (HCE)**
 
- Material and piece-square tables
- King placement tapered between middlegame and endgame
- Passed, doubled and isolated pawns
- Bishop pair
- Basic insufficient material detection
 
The plan is to use this evaluation to generate cheap training data for an NNUE.

## Usage
 
Artemisia supports UCI, so you can load it into any UCI-compatible GUI or talk to it from a terminal:
 
```
uci
position startpos moves e2e4 e7e5
go movetime 1000
```
 
| Option | Default | Description |
| --- | --- | --- |
| `Hash` | 16 | Transposition table size in MB (1 to 4096) |
| `Clear Hash` | | Clears the table and other saved search state |
 
`go` also accepts `depth`, `infinite`, the usual clock settings (`wtime`, `btime`, `winc`, `binc`, `movestogo`) and `perft <depth>`.

## TODO
 
- [ ] Improve the evaluation. Positionally it's terrible; tactically it's less terrible, but still terrible.
- [ ] Find out why speed sits at 500-550k nps and push it towards 1M nps.
- [ ] Add more heuristics, such as null move pruning.
- [ ] Fix UCI `setoption` handling and the PV bugs.
- [ ] Write my own board, piece, move representation and move generation to drop the dependency on water. This might also remove the need to generate every move just to detect checkmate.
- [ ] Make a logo based on the name.

## Contribute

There's a lot missing, a lot to do, and any help is very welcome. 😭 I have some logo ideas, but I'll gladly accept yours if you make one. :)

(as long as it's not AI-generated)

## Acknowledgements

Board representation and move generation use are handled by [**water**](https://github.com/trevorswan11/water).

## Why Artemisia?

Artemisia I of Caria was a queen who commanded her own ships at the Battle of Salamis.

When she was cornered during the retreat, she rammed a ship on her own side, fooled her pursuer into breaking off, and got away.

this was pretty inspirint to me, so I named my chess engine after it. :)