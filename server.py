"""
server.py  —  Python backend for Anti-Reversi
==============================================
Drop-in replacement for the SWI-Prolog server.
Exposes IDENTICAL API endpoints on port 8081
(use 8081 to run both servers simultaneously for comparison).

Endpoints:
  POST /api/init          {forbidden:[idx,...]}  → {board:[...64], player:-1}
  POST /api/move          {board:[...], depth:4, bot_player:-1} → {row,col,board}
  POST /api/valid_moves   {board:[...], player:-1|1} → {moves:[{row,col},...]}
  POST /api/game_over     {board:[...]} → {over:bool, winner?, black, white}

No dependencies beyond stdlib. Run:
    python3 server.py
"""

from __future__ import annotations
import json, random
from http.server import BaseHTTPRequestHandler, HTTPServer
from typing import Optional

# ──────────────────────────────────────────────────────────────
# SECTION 1: Constants  (mirrors Prolog encoding)
# ──────────────────────────────────────────────────────────────

EMPTY, BLACK, WHITE, FORBIDDEN = 0, -1, 1, 2

# 8 directions — Prolog iterates via backtracking over direction/2 facts;
# Python uses an explicit list.
DIRS = [(-1,-1),(-1,0),(-1,1),(0,-1),(0,1),(1,-1),(1,0),(1,1)]

# ──────────────────────────────────────────────────────────────
# SECTION 2: Anti-Reversi Weight Table
# Mirrors Prolog: cell_weight(?Row, ?Col, ?Weight)
#
# MULTIDIRECTIONALITY NOTE:
#   Prolog cell_weight/3 mode is (??,?) — one predicate, 3 use cases.
#   Python requires separate functions per direction (see below).
# ──────────────────────────────────────────────────────────────

def _build_weights() -> list:
    w = [[0]*8 for _ in range(8)]
    for r,c in [(0,0),(0,7),(7,0),(7,7)]:          w[r][c] = -1000  # corners
    for r,c in [(1,1),(1,6),(6,1),(6,6)]:          w[r][c] =  500   # X-squares
    for r,c in [(0,1),(1,0),(0,6),(1,7),
                (6,0),(7,1),(6,7),(7,6)]:           w[r][c] =  200   # C-squares
    for i in range(2,6):
        w[0][i]=w[7][i]=w[i][0]=w[i][7] = -100                       # edges
    return w

WEIGHTS = _build_weights()

# ──────────────────────────────────────────────────────────────
# SECTION 3: Board Utilities
# Mirrors Prolog: in_bounds/2, get_cell/4, set_cell/4
# ──────────────────────────────────────────────────────────────

def in_bounds(r: int, c: int) -> bool:
    """Mirrors Prolog: in_bounds(?Row, ?Col)"""
    return 0 <= r <= 7 and 0 <= c <= 7

def get_cell(board: list, r: int, c: int) -> int:
    """Mirrors Prolog: get_cell(+Board, +Row, +Col, -Val)"""
    return board[r*8+c]

def set_cell(board: list, r: int, c: int, v: int) -> list:
    """Immutable update. Mirrors Prolog: set_cell(+Board, +Idx, +Val, -New)"""
    b = board[:]
    b[r*8+c] = v
    return b

def initial_board(forbidden: list = None) -> list:
    """Mirrors Prolog: initial_board(+Forbidden, -Board)"""
    b = [EMPTY]*64
    b[3*8+3]=WHITE; b[3*8+4]=BLACK
    b[4*8+3]=BLACK; b[4*8+4]=WHITE
    if forbidden:
        for idx in forbidden:
            if b[idx] == EMPTY:
                b[idx] = FORBIDDEN
    return b

def count_pieces(board: list, player: int) -> int:
    """Mirrors Prolog: count_pieces(+Board, +Player, -Count)"""
    return sum(1 for v in board if v == player)

# ──────────────────────────────────────────────────────────────
# SECTION 4: Move Validation
# Mirrors Prolog: valid_move/4, can_flip_in_dir/7, scan_for_anchor/8
# ──────────────────────────────────────────────────────────────

def get_flips(board: list, player: int, row: int, col: int) -> list:
    """
    Mirrors Prolog: collect_all_flips/7 + walk_line/8
    Prolog uses RECURSION; Python uses WHILE loops — same logic.
    """
    opp = -player
    flips = []
    for dr,dc in DIRS:
        line = []
        r,c = row+dr, col+dc
        while in_bounds(r,c) and get_cell(board,r,c) == opp:
            line.append(r*8+c)
            r+=dr; c+=dc
        if line and in_bounds(r,c) and get_cell(board,r,c) == player:
            flips.extend(line)
    return flips

def is_valid_move(board: list, player: int, row: int, col: int) -> bool:
    """Mirrors Prolog: valid_move(+Board, +Player, +Row, +Col)"""
    return get_cell(board,row,col) == EMPTY and bool(get_flips(board,player,row,col))

def valid_moves(board: list, player: int) -> list:
    """
    Mirrors Prolog: valid_moves(+Board, +Player, -Moves)

    PROLOG — 4 рядки, без явних циклів:
        valid_moves(Board, Player, Moves) :-
            findall(Row-Col,
                (between(0,7,Row), between(0,7,Col),
                 valid_move(Board, Player, Row, Col)),
            Moves).

    PYTHON — явні вкладені цикли (~4 рядки але іншої природи):
    """
    return [(r,c) for r in range(8) for c in range(8)
            if is_valid_move(board, player, r, c)]

# ──────────────────────────────────────────────────────────────
# SECTION 5: Executing a Move
# Mirrors Prolog: make_move/5, flip_cells/4
# ──────────────────────────────────────────────────────────────

def apply_move(board: list, player: int, row: int, col: int) -> list:
    """Mirrors Prolog: make_move(+Board, +Player, +Row, +Col, -NewBoard)"""
    flips = get_flips(board, player, row, col)
    b = set_cell(board, row, col, player)
    for idx in flips:
        b[idx] = player
    return b

# ──────────────────────────────────────────────────────────────
# SECTION 6: Board Evaluation
# Mirrors Prolog: evaluate_board/3, positional_score/3
# ──────────────────────────────────────────────────────────────

def evaluate_board(board: list, bot: int) -> int:
    """
    Mirrors Prolog: evaluate_board(+Board, +BotPlayer, -Score)
    Three components identical to Prolog version.
    """
    opp = -bot
    bc = count_pieces(board, bot)
    oc = count_pieces(board, opp)
    piece_diff = (oc - bc) * 10

    my_pos  = sum(WEIGHTS[i//8][i%8] for i,v in enumerate(board) if v==bot)
    opp_pos = sum(WEIGHTS[i//8][i%8] for i,v in enumerate(board) if v==opp)
    pos_score = opp_pos - my_pos

    bot_mob = len(valid_moves(board, bot))
    opp_mob = len(valid_moves(board, opp))
    mob_score = (bot_mob - opp_mob) * (-3)

    return piece_diff + pos_score + mob_score

# ──────────────────────────────────────────────────────────────
# SECTION 7: Minimax + Alpha-Beta
# Mirrors Prolog: minimax_ab/6, ab_max/9, ab_min/9
# ──────────────────────────────────────────────────────────────

def minimax_ab(board: list, player: int, depth: int,
               alpha: float, beta: float, bot: int
               ) -> tuple[Optional[tuple], int]:
    """
    Mirrors Prolog: minimax_ab(+Board, +Player, +Depth, +Alpha, +Beta, -Result)

    KEY DIFFERENCE:
      Prolog builds the search tree via AUTOMATIC backtracking.
      Python manages recursion EXPLICITLY with if/else branching.
    """
    if depth == 0:
        return None, evaluate_board(board, bot)

    moves = valid_moves(board, player)
    if not moves:
        if not valid_moves(board, -player):
            return None, evaluate_board(board, bot)
        return minimax_ab(board, -player, depth, alpha, beta, bot)

    maximising = (player == bot)
    best_move  = None
    best_score = float('-inf') if maximising else float('inf')

    for r,c in moves:
        nb = apply_move(board, player, r, c)
        _, score = minimax_ab(nb, -player, depth-1, alpha, beta, bot)

        if maximising:
            if score > best_score:
                best_score, best_move = score, (r,c)
            alpha = max(alpha, best_score)
        else:
            if score < best_score:
                best_score, best_move = score, (r,c)
            beta = min(beta, best_score)

        if beta <= alpha:   # ← Alpha-Beta cut-off (same as Prolog)
            break

    return best_move, best_score

def get_ai_move(board: list, bot: int, depth: int = 4):
    """Mirrors Prolog HTTP handler: handle_move/1"""
    move, _ = minimax_ab(board, bot, depth, float('-inf'), float('inf'), bot)
    return move

# ──────────────────────────────────────────────────────────────
# SECTION 8: Game-Over
# Mirrors Prolog: game_over/3
# ──────────────────────────────────────────────────────────────

def game_over(board: list) -> Optional[dict]:
    """Mirrors Prolog: game_over(+Board, -Winner, -Counts)"""
    if valid_moves(board, BLACK) or valid_moves(board, WHITE):
        return None
    bc = count_pieces(board, BLACK)
    wc = count_pieces(board, WHITE)
    winner = 'black' if bc < wc else ('white' if wc < bc else 'draw')
    return {'over': True, 'winner': winner, 'black': bc, 'white': wc}

# ──────────────────────────────────────────────────────────────
# SECTION 9: HTTP Server  (mirrors Prolog HTTP handlers)
# ──────────────────────────────────────────────────────────────

PORT = 8081   # 8080 = Prolog,  8081 = Python  (run both simultaneously!)

class Handler(BaseHTTPRequestHandler):

    def log_message(self, fmt, *args):
        print(f'[Python server] {fmt % args}')

    def _send_json(self, data: dict, status: int = 200):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
        self.send_header('Access-Control-Allow-Headers', 'Content-Type')
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self.send_response(200)
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
        self.send_header('Access-Control-Allow-Headers', 'Content-Type')
        self.end_headers()

    def do_POST(self):
        length = int(self.headers.get('Content-Length', 0))
        body   = json.loads(self.rfile.read(length)) if length else {}

        if self.path == '/api/init':
            self._handle_init(body)
        elif self.path == '/api/move':
            self._handle_move(body)
        elif self.path == '/api/valid_moves':
            self._handle_valid_moves(body)
        elif self.path == '/api/game_over':
            self._handle_game_over(body)
        else:
            self._send_json({'error': 'not found'}, 404)

    # ── /api/init ─────────────────────────────────────────────
    # Mirrors Prolog: handle_init/1
    # POST {forbidden:[idx,...]}  →  {board:[...64], player:-1}
    def _handle_init(self, data: dict):
        forbidden = data.get('forbidden', [])
        board = initial_board(forbidden)
        self._send_json({'board': board, 'player': BLACK})

    # ── /api/move ─────────────────────────────────────────────
    # Mirrors Prolog: handle_move/1
    # POST {board:[...], depth:4, bot_player:-1}
    # →   {row:int, col:int, score:int, board:[...]}
    def _handle_move(self, data: dict):
        board      = data['board']
        depth      = int(data.get('depth', 4))
        bot_player = int(data.get('bot_player', BLACK))

        move = get_ai_move(board, bot_player, depth)
        if move is None:
            self._send_json({'error': 'no moves available'}, 400)
            return

        r, c = move
        new_board = apply_move(board, bot_player, r, c)
        _, score  = minimax_ab(board, bot_player, 1,
                               float('-inf'), float('inf'), bot_player)
        self._send_json({'row': r, 'col': c, 'score': score, 'board': new_board})

    # ── /api/valid_moves ──────────────────────────────────────
    # Mirrors Prolog: handle_valid_moves/1
    # POST {board:[...], player:-1|1}
    # →   {moves:[{row:int, col:int},...]}
    def _handle_valid_moves(self, data: dict):
        board  = data['board']
        player = int(data['player'])
        moves  = valid_moves(board, player)
        self._send_json({'moves': [{'row': r, 'col': c} for r,c in moves]})

    # ── /api/game_over ────────────────────────────────────────
    # Mirrors Prolog: handle_game_over/1
    # POST {board:[...]}
    # →   {over:bool, winner?:str, black:int, white:int}
    def _handle_game_over(self, data: dict):
        board  = data['board']
        result = game_over(board)
        if result:
            self._send_json(result)
        else:
            bc = count_pieces(board, BLACK)
            wc = count_pieces(board, WHITE)
            self._send_json({'over': False, 'black': bc, 'white': wc})


# ──────────────────────────────────────────────────────────────
# ENTRY POINT
# ──────────────────────────────────────────────────────────────

if __name__ == '__main__':
    print(f'╔══════════════════════════════════════════╗')
    print(f'║   Anti-Reversi  —  Python HTTP Server   ║')
    print(f'║   http://localhost:{PORT}                  ║')
    print(f'║   Same API as Prolog server (port 8080)  ║')
    print(f'╚══════════════════════════════════════════╝')
    print(f'\nEndpoints:')
    print(f'  POST /api/init')
    print(f'  POST /api/move')
    print(f'  POST /api/valid_moves')
    print(f'  POST /api/game_over')
    print(f'\nPress Ctrl+C to stop.\n')
    HTTPServer(('', PORT), Handler).serve_forever()
