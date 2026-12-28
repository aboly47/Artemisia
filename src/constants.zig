pub const ENGINE_NAME = "Artemisia";
pub const ENGINE_AUTHOR = "Abolfazl Malekpour";
pub const START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

pub const DEFAULT_DEPTH: u8 = 5;
pub const MAX_SEARCH_DEPTH: u8 = 64;
pub const INFINITE_DEPTH: u8 = 255;

pub const DEFAULT_MOVES_TO_GO: u64 = 30;
pub const TIME_RESERVE_DIVISOR: u64 = 5;
pub const MIN_MOVE_TIME_MS: u64 = 10;
pub const MAX_MOVE_TIME_MS: u64 = 15_000;

pub const INFINITE: i32 = 30_000;
pub const MATE_SCORE: i32 = 29_000;
pub const MAX_PLY: u8 = 128;
pub const DELTA_MARGIN: i32 = 200;
pub const DEFAULT_HASH_MB: usize = 16;
pub const MIN_HASH_MB: usize = 1;
pub const MAX_HASH_MB: usize = 4096;
pub const TIME_CHECK_INTERVAL: u64 = 1024;
pub const ASPIRATION_START_DEPTH: u8 = 5;
pub const ASPIRATION_DELTA: i32 = 50;
pub const MAX_PV_LENGTH: usize = 32;

pub const HISTORY_CAP: usize = 4096;
pub const HISTORY_KEEP: usize = 1024;
pub const HISTORY_SLACK: usize = 400;

pub const HISTORY_LIMIT: i32 = 16_384;

// Score tiers: TT move > promotions > captures > killers > history.
pub const SCORE_TT: i32 = 2_000_000;
pub const SCORE_PROMOTION: i32 = 1_500_000;
pub const SCORE_CAPTURE: i32 = 1_000_000;
pub const SCORE_KILLER_1: i32 = 900_000;
pub const SCORE_KILLER_2: i32 = 800_000;

pub const PIECE_VALUES = [_]i32{ 100, 320, 330, 500, 900, 0, 0 }; // The second zero is for the none piecetype of empty squares.

pub const PST_PAWN = [64]i32{
    0,  0,  0,   0,   0,   0,   0,  0,
    50, 50, 50,  50,  50,  50,  50, 50,
    10, 10, 20,  30,  30,  20,  10, 10,
    5,  5,  10,  25,  25,  10,  5,  5,
    0,  0,  0,   20,  20,  0,   0,  0,
    5,  -5, -10, 0,   0,   -10, -5, 5,
    5,  10, 10,  -20, -20, 10,  10, 5,
    0,  0,  0,   0,   0,   0,   0,  0,
};

pub const PST_KNIGHT = [64]i32{
    -50, -40, -30, -30, -30, -30, -40, -50,
    -40, -20, 0,   0,   0,   0,   -20, -40,
    -30, 0,   10,  15,  15,  10,  0,   -30,
    -30, 5,   15,  20,  20,  15,  5,   -30,
    -30, 0,   15,  20,  20,  15,  0,   -30,
    -30, 5,   10,  15,  15,  10,  5,   -30,
    -40, -20, 0,   5,   5,   0,   -20, -40,
    -50, -40, -30, -30, -30, -30, -40, -50,
};

pub const PST_BISHOP = [64]i32{
    -20, -10, -10, -10, -10, -10, -10, -20,
    -10, 0,   0,   0,   0,   0,   0,   -10,
    -10, 0,   5,   10,  10,  5,   0,   -10,
    -10, 5,   5,   10,  10,  5,   5,   -10,
    -10, 0,   10,  10,  10,  10,  0,   -10,
    -10, 10,  10,  10,  10,  10,  10,  -10,
    -10, 5,   0,   0,   0,   0,   5,   -10,
    -20, -10, -10, -10, -10, -10, -10, -20,
};

pub const PST_ROOK = [64]i32{
    0,  0,  0,  0,  0,  0,  0,  0,
    5,  10, 10, 10, 10, 10, 10, 5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    0,  0,  0,  5,  5,  0,  0,  0,
};

pub const PST_QUEEN = [64]i32{
    -20, -10, -10, -5, -5, -10, -10, -20,
    -10, 0,   0,   0,  0,  0,   0,   -10,
    -10, 0,   5,   5,  5,  5,   0,   -10,
    -5,  0,   5,   5,  5,  5,   0,   -5,
    0,   0,   5,   5,  5,  5,   0,   -5,
    -10, 5,   5,   5,  5,  5,   0,   -10,
    -10, 0,   5,   0,  0,  0,   0,   -10,
    -20, -10, -10, -5, -5, -10, -10, -20,
};

pub const PST_KING_MG = [64]i32{
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -20, -30, -30, -40, -40, -30, -30, -20,
    -10, -20, -20, -20, -20, -20, -20, -10,
    20,  20,  0,   0,   0,   0,   20,  20,
    20,  30,  10,  0,   0,   10,  30,  20,
};

pub const PST_KING_EG = [64]i32{
    -50, -40, -30, -20, -20, -30, -40, -50,
    -30, -20, -10, 0,   0,   -10, -20, -30,
    -30, -10, 20,  30,  30,  20,  -10, -30,
    -30, -10, 30,  40,  40,  30,  -10, -30,
    -30, -10, 30,  40,  40,  30,  -10, -30,
    -30, -10, 20,  30,  30,  20,  -10, -30,
    -30, -30, 0,   0,   0,   0,   -30, -30,
    -50, -30, -30, -30, -30, -30, -30, -50,
};

pub const PASSED_PAWN_BONUS = [8]i32{
    0, // Rank 1
    0,
    10,
    20,
    35,
    60,
    100,
    0, // Rank 8
};

// bonuses for stuff.

pub const BISHOP_PAIR_BONUS: i32 = 30;
pub const DOUBLED_PAWN_PENALTY: i32 = 12;
pub const ISOLATED_PAWN_PENALTY: i32 = 10;

pub const MAX_GAME_PHASE: i32 = 24;

pub const TEMPO_BONUS: i32 = 10;

pub const UNDEVELOPED_PENALTY: i32 = 12;
pub const EARLY_QUEEN_PENALTY: i32 = 20;

pub const KNIGHT_MOBILITY: i32 = 4;
pub const BISHOP_MOBILITY: i32 = 4;
pub const ROOK_MOBILITY: i32 = 2;
pub const QUEEN_MOBILITY: i32 = 1;

pub const KNIGHT_OUTPOST_BONUS: i32 = 20;
pub const BAD_BISHOP_PENALTY: i32 = 3;
pub const ROOK_OPEN_FILE_BONUS: i32 = 25;
pub const ROOK_SEMI_OPEN_FILE_BONUS: i32 = 12;
pub const ROOK_SEVENTH_BONUS: i32 = 20;

pub const SHIELD_PAWN_CLOSE: i32 = 12;
pub const SHIELD_PAWN_FAR: i32 = 7;
pub const FIANCHETTO_BONUS: i32 = 10;
pub const LUFT_BONUS: i32 = 8;
pub const KING_SEMI_OPEN_FILE_PENALTY: i32 = 12;
pub const KING_OPEN_FILE_PENALTY: i32 = 10;
pub const EXPOSED_KING_PENALTY: i32 = 25;
pub const KING_ATTACK_MAX: i32 = 150;
