/* ===================================================================
   Anti-Reversi — Prolog Game Engine
   Author: Student Project
   Goal: End the game with the FEWEST pieces of your color
   
   AI Method: Minimax with Alpha-Beta Pruning
   Depth: configurable (default 4 half-moves)
   
   Board encoding:
     -1 = Black piece
      1 = White piece
      0 = Empty cell
      2 = Forbidden cell (cannot be played on)
   
   Board layout: flat list of 64 elements, row-major (0..63)
   Position (Row, Col) -> Index = Row * 8 + Col
   =================================================================== */

:- module(anti_reversi, [
    initial_board/2,        % +Forbidden, -Board
    valid_moves/3,          % +Board, +Player, -Moves
    make_move/5,            % +Board, +Player, +Row, +Col, -NewBoard
    minimax_ab/6,           % +Board, +Player, +Depth, +Alpha, +Beta, -Result
    game_over/3,            % +Board, -Winner, -Counts
    count_pieces/3,         % +Board, +Player, -Count
    evaluate_board/3,       % +Board, +PerspectivePlayer, -Score
    cell_weight/3           % ?Row, ?Col, ?Weight
]).

:- use_module(library(lists)).
:- use_module(library(apply)).
:- use_module(library(aggregate)).

/* -------------------------------------------------------------------
   SECTION 1: Board Initialisation
   ------------------------------------------------------------------- */

%% initial_board(+ForbiddenIndices:list(integer), -Board:list(integer))
%
%  Creates the standard 8×8 Reversi starting position and marks
%  the requested cells as forbidden (value 2).
%
%  Multidirectionality note: This predicate is deterministic;
%  ForbiddenIndices must be ground (+), Board is output (-).

initial_board(Forbidden, Board) :-
    length(Base, 64),
    maplist(=(0), Base),
    set_cell(Base, 27, 1,  B1),   % (3,3) White
    set_cell(B1,  28, -1, B2),    % (3,4) Black
    set_cell(B2,  35, -1, B3),    % (4,3) Black
    set_cell(B3,  36, 1,  B4),    % (4,4) White
    foldl(mark_forbidden, Forbidden, B4, Board).

mark_forbidden(Idx, Board, NewBoard) :-
    nth0(Idx, Board, 0), !,        % Only mark empty cells
    set_cell(Board, Idx, 2, NewBoard).
mark_forbidden(_, Board, Board).   % Skip if not empty


/* -------------------------------------------------------------------
   SECTION 2: Low-level Board Access
   ------------------------------------------------------------------- */

%% set_cell(+Board:list, +Idx:integer, +Val:integer, -NewBoard:list)
%
%  Replaces element at position Idx with Val.
%  Mode: set_cell(+,+,+,-)

set_cell(Board, Idx, Val, NewBoard) :-
    length(Prefix, Idx),
    append(Prefix, [_|Tail], Board),
    append(Prefix, [Val|Tail], NewBoard).

%% get_cell(+Board:list, +Row:integer, +Col:integer, -Val:integer)
%
%  Reads the value at (Row, Col).
%  Mode: get_cell(+,+,+,-)

get_cell(Board, Row, Col, Val) :-
    Idx is Row * 8 + Col,
    nth0(Idx, Board, Val).

%% in_bounds(?Row:integer, ?Col:integer)
%
%  True when (Row, Col) is within the 8×8 board.
%  Multidirectional: can enumerate valid positions if Row/Col are unbound.

in_bounds(Row, Col) :-
    Row >= 0, Row =< 7,
    Col >= 0, Col =< 7.


/* -------------------------------------------------------------------
   SECTION 3: Direction Enumeration
   ------------------------------------------------------------------- */

%% direction(?DR:integer, ?DC:integer)
%
%  The 8 cardinal/diagonal directions.
%  Multidirectional: can enumerate all directions on backtracking.

direction(-1, -1). direction(-1, 0). direction(-1,  1).
direction( 0, -1).                   direction( 0,  1).
direction( 1, -1). direction( 1, 0). direction( 1,  1).


/* -------------------------------------------------------------------
   SECTION 4: Move Validation
   ------------------------------------------------------------------- */

%% valid_moves(+Board:list, +Player:integer, -Moves:list)
%
%  Collects all (Row-Col) pairs where Player may legally place a piece.
%  A legal move must flip at least one opponent piece.
%
%  Mode: valid_moves(+,+,-)
%  Multidirectionality: Player must be ground; Moves is always output.

valid_moves(Board, Player, Moves) :-
    findall(Row-Col,
        (between(0, 7, Row),
         between(0, 7, Col),
         valid_move(Board, Player, Row, Col)),
        Moves).

%% valid_move(+Board, +Player, +Row, +Col)
%
%  Succeeds iff placing Player's piece at (Row,Col) is legal.
%  Mode: valid_move(+,+,+,+)

valid_move(Board, Player, Row, Col) :-
    get_cell(Board, Row, Col, 0),        % Cell must be empty
    Opp is -Player,
    direction(DR, DC),                   % Try each direction
    can_flip_in_dir(Board, Player, Opp, Row, Col, DR, DC).

%% can_flip_in_dir(+Board, +Player, +Opp, +Row, +Col, +DR, +DC)
%
%  Succeeds if there is a valid "sandwich" in direction (DR,DC):
%  at least one Opp piece, then a Player piece, with no gaps.

can_flip_in_dir(Board, Player, Opp, Row, Col, DR, DC) :-
    NR is Row + DR, NC is Col + DC,
    in_bounds(NR, NC),
    get_cell(Board, NR, NC, Opp),        % First neighbour must be opponent
    scan_for_anchor(Board, Player, Opp, NR, NC, DR, DC).

%% scan_for_anchor(+Board, +Player, +Opp, +Row, +Col, +DR, +DC)
%
%  Walks along direction until it finds Player's piece (valid) or fails.

scan_for_anchor(Board, Player, _Opp, Row, Col, DR, DC) :-
    NR is Row + DR, NC is Col + DC,
    in_bounds(NR, NC),
    get_cell(Board, NR, NC, Player), !.  % Found anchor piece — valid!
scan_for_anchor(Board, Player, Opp, Row, Col, DR, DC) :-
    NR is Row + DR, NC is Col + DC,
    in_bounds(NR, NC),
    get_cell(Board, NR, NC, Opp),        % Keep scanning opponent pieces
    scan_for_anchor(Board, Player, Opp, NR, NC, DR, DC).


/* -------------------------------------------------------------------
   SECTION 5: Executing a Move (Flipping Pieces)
   ------------------------------------------------------------------- */

%% make_move(+Board, +Player, +Row, +Col, -NewBoard)
%
%  Places Player's piece at (Row,Col) and flips all captured pieces.
%  Mode: make_move(+,+,+,+,-)

make_move(Board, Player, Row, Col, NewBoard) :-
    Idx is Row * 8 + Col,
    set_cell(Board, Idx, Player, B1),   % Place piece
    Opp is -Player,
    collect_all_flips(B1, Player, Opp, Row, Col, FlipIdxs),
    flip_cells(B1, Player, FlipIdxs, NewBoard).

%% collect_all_flips(+Board, +Player, +Opp, +Row, +Col, -Flips)
%
%  Collects indices of all pieces to flip across all 8 directions.

collect_all_flips(Board, Player, Opp, Row, Col, Flips) :-
    findall(Idx,
        (direction(DR, DC),
         collect_dir_flips(Board, Player, Opp, Row, Col, DR, DC, Idxs),
         member(Idx, Idxs)),
        AllRaw),
    sort(AllRaw, Flips).

%% collect_dir_flips(+Board, +Player, +Opp, +Row, +Col, +DR, +DC, -Idxs)
%
%  Returns indices to flip in one specific direction, or fails if no flip.

collect_dir_flips(Board, Player, Opp, Row, Col, DR, DC, Idxs) :-
    NR is Row + DR, NC is Col + DC,
    in_bounds(NR, NC),
    get_cell(Board, NR, NC, Opp),
    walk_line(Board, Player, Opp, NR, NC, DR, DC, [], Idxs).

%% walk_line(+Board, +Player, +Opp, +Row, +Col, +DR, +DC, +Acc, -Flips)
%
%  Recursively collects flippable pieces. Returns Acc when anchor found.

walk_line(Board, Player, _Opp, Row, Col, DR, DC, Acc, Flips) :-
    NR is Row + DR, NC is Col + DC,
    in_bounds(NR, NC),
    get_cell(Board, NR, NC, Player), !,  % Anchor found
    Idx is Row * 8 + Col,
    Flips = [Idx | Acc].
walk_line(Board, Player, Opp, Row, Col, DR, DC, Acc, Flips) :-
    NR is Row + DR, NC is Col + DC,
    in_bounds(NR, NC),
    get_cell(Board, NR, NC, Opp),
    Idx is Row * 8 + Col,
    walk_line(Board, Player, Opp, NR, NC, DR, DC, [Idx|Acc], Flips).

%% flip_cells(+Board, +Player, +Indices, -NewBoard)
%
%  Replaces each cell in Indices with Player's colour.

flip_cells(Board, _, [], Board).
flip_cells(Board, Player, [Idx|Rest], NewBoard) :-
    set_cell(Board, Idx, Player, B1),
    flip_cells(B1, Player, Rest, NewBoard).


/* -------------------------------------------------------------------
   SECTION 6: Piece Counting
   ------------------------------------------------------------------- */

%% count_pieces(+Board, +Player, -Count)
%
%  Counts how many pieces of Player's colour are on the board.
%  Mode: count_pieces(+,+,-)
%  Multidirectionality: Player = -1, 1, or 2 (forbidden cells count)

count_pieces(Board, Player, Count) :-
    aggregate_all(count, (nth0(_, Board, Player)), Count).


/* -------------------------------------------------------------------
   SECTION 7: Position Evaluation (Anti-Reversi Heuristic)
   ------------------------------------------------------------------- */

%% cell_weight(?Row, ?Col, ?Weight)
%
%  Anti-Reversi weight table:
%    CORNERS (-1000): Permanent — terrible for anti-reversi
%    X-squares (+500): Force opponent into corners — excellent
%    C-squares (+200): Good pressure squares
%    Edges (-100): Hard to flip back — bad
%    Centre (0): Neutral
%
%  Multidirectional: can query weight of any cell, or find cells by weight.

cell_weight(0, 0, -1000). cell_weight(0, 7, -1000).
cell_weight(7, 0, -1000). cell_weight(7, 7, -1000).

cell_weight(1, 1,  500).  cell_weight(1, 6,  500).
cell_weight(6, 1,  500).  cell_weight(6, 6,  500).

cell_weight(0, 1,  200).  cell_weight(1, 0,  200).
cell_weight(0, 6,  200).  cell_weight(1, 7,  200).
cell_weight(6, 0,  200).  cell_weight(7, 1,  200).
cell_weight(6, 7,  200).  cell_weight(7, 6,  200).

cell_weight(0, C, -100) :- between(2, 5, C).
cell_weight(7, C, -100) :- between(2, 5, C).
cell_weight(R, 0, -100) :- between(2, 5, R).
cell_weight(R, 7, -100) :- between(2, 5, R).

cell_weight(_, _,    0).  % Default: centre cells


%% positional_score(+Board, +Player, -Score)
%
%  Sum of anti-reversi weights for Player's pieces minus Opponent's.
%  In anti-reversi: bad positions (negative weights) are good for us.
%  Mode: positional_score(+,+,-)

positional_score(Board, Player, Score) :-
    Opp is -Player,
    findall(W, (
        between(0, 7, R), between(0, 7, C),
        get_cell(Board, R, C, Player),
        cell_weight(R, C, W)
    ), MyWeights),
    findall(W, (
        between(0, 7, R), between(0, 7, C),
        get_cell(Board, R, C, Opp),
        cell_weight(R, C, W)
    ), OppWeights),
    sumlist(MyWeights, MyPos),
    sumlist(OppWeights, OppPos),
    % Anti-reversi: bad positions for us (low MyPos) = good score
    % We want to be in bad spots so opponent doesn't want to flip us back
    Score is OppPos - MyPos.

%% evaluate_board(+Board, +BotPlayer, -Score)
%
%  Composite heuristic for anti-reversi from BotPlayer's perspective.
%  Higher Score = better for BotPlayer.
%
%  Components:
%    1. Piece difference (fewer own pieces = higher score)
%    2. Positional weights (avoid stable/corner positions)
%    3. Mobility (fewer own moves = less forced captures)
%
%  Mode: evaluate_board(+,+,-)

evaluate_board(Board, BotPlayer, Score) :-
    Opp is -BotPlayer,
    count_pieces(Board, BotPlayer, BotCount),
    count_pieces(Board, Opp, OppCount),

    % Component 1: Piece count — anti-reversi: fewer = better
    PieceDiff is (OppCount - BotCount) * 10,

    % Component 2: Positional value
    positional_score(Board, BotPlayer, PosScore),

    % Component 3: Mobility — fewer available moves for bot = less danger
    valid_moves(Board, BotPlayer, BotMoves),
    length(BotMoves, BotMob),
    valid_moves(Board, Opp, OppMoves),
    length(OppMoves, OppMob),
    MobScore is (BotMob - OppMob) * (-3),  % Fewer bot moves = good

    Score is PieceDiff + PosScore + MobScore.


/* -------------------------------------------------------------------
   SECTION 8: Minimax with Alpha-Beta Pruning
   ------------------------------------------------------------------- */

/*
   Anti-Reversi Minimax framing:
     - BotPlayer (-1 / Black) is the MINIMISER of its own pieces
       but we frame this as MAXIMISING the evaluate_board score
       (which is already inverted: fewer pieces = higher score)
     - Human (1 / White) is the opponent who the bot assumes will
       also play optimally (maximising their own anti-reversi score)
   
   This is a zero-sum formulation:
     - At bot's node: pick child with MAXIMUM score
     - At human's node: pick child with MINIMUM score (from bot's view)
   
   Alpha-Beta parameters:
     Alpha = best score guaranteed for Maximiser so far (-inf at root)
     Beta  = best score guaranteed for Minimiser so far (+inf at root)
   Pruning: if Beta <= Alpha, prune remaining siblings.
*/

%% minimax_ab(+Board, +CurrentPlayer, +Depth, +Alpha, +Beta, -BestRowCol-Score)
%
%  Returns the best move (Row-Col pair) and its score.
%  BotPlayer is always -1 (hardcoded as Maximiser of evaluate_board).
%  Mode: minimax_ab(+,+,+,+,+,-)

minimax_ab(Board, _Player, 0, _Alpha, _Beta, nil-Score) :-
    !,
    evaluate_board(Board, -1, Score).

minimax_ab(Board, Player, Depth, Alpha, Beta, BestMove-BestScore) :-
    valid_moves(Board, Player, Moves),
    Moves \= [], !,
    Opp is -Player,
    NextDepth is Depth - 1,
    (Player =:= -1 ->                % Bot's turn: MAXIMISE
        ab_max(Moves, Board, Player, Opp, NextDepth, Alpha, Beta,
               nil-(-1000000), BestMove-BestScore)
    ;                                % Human's turn: MINIMISE (from bot's POV)
        ab_min(Moves, Board, Player, Opp, NextDepth, Alpha, Beta,
               nil-1000000, BestMove-BestScore)
    ).

minimax_ab(Board, Player, Depth, Alpha, Beta, BestMove-BestScore) :-
    % No moves: pass to opponent
    Opp is -Player,
    valid_moves(Board, Opp, OppMoves),
    OppMoves \= [], !,
    minimax_ab(Board, Opp, Depth, Alpha, Beta, BestMove-BestScore).

minimax_ab(Board, _Player, _Depth, _Alpha, _Beta, nil-Score) :-
    % Game over: static evaluation
    evaluate_board(Board, -1, Score).


%% ab_max(+Moves, +Board, +Player, +Opp, +Depth, +Alpha, +Beta,
%%        +CurrentBest, -FinalBest)
%
%  Iterates moves for the Maximiser (BotPlayer = -1).

ab_max([], _, _, _, _, _, _, Best, Best).
ab_max([R-C|Rest], Board, Player, Opp, Depth, Alpha, Beta,
       CBM-CBS, FinalMove-FinalScore) :-
    make_move(Board, Player, R, C, NewBoard),
    minimax_ab(NewBoard, Opp, Depth, Alpha, Beta, _-Score),
    ( Score > CBS ->
        NewBest = (R-C)-Score
    ;
        NewBest = CBM-CBS
    ),
    NewBest = _-NewBestScore,
    NewAlpha is max(Alpha, NewBestScore),
    ( NewAlpha >= Beta ->             % Beta cut-off (prune remaining siblings)
        FinalMove-FinalScore = NewBest
    ;
        ab_max(Rest, Board, Player, Opp, Depth, NewAlpha, Beta,
               NewBest, FinalMove-FinalScore)
    ).


%% ab_min(+Moves, +Board, +Player, +Opp, +Depth, +Alpha, +Beta,
%%        +CurrentBest, -FinalBest)
%
%  Iterates moves for the Minimiser (Human player).

ab_min([], _, _, _, _, _, _, Best, Best).
ab_min([R-C|Rest], Board, Player, Opp, Depth, Alpha, Beta,
       CBM-CBS, FinalMove-FinalScore) :-
    make_move(Board, Player, R, C, NewBoard),
    minimax_ab(NewBoard, Opp, Depth, Alpha, Beta, _-Score),
    ( Score < CBS ->
        NewBest = (R-C)-Score
    ;
        NewBest = CBM-CBS
    ),
    NewBest = _-NewBestScore,
    NewBeta is min(Beta, NewBestScore),
    ( Alpha >= NewBeta ->             % Alpha cut-off
        FinalMove-FinalScore = NewBest
    ;
        ab_min(Rest, Board, Player, Opp, Depth, Alpha, NewBeta,
               NewBest, FinalMove-FinalScore)
    ).


/* -------------------------------------------------------------------
   SECTION 9: Game-Over Detection
   ------------------------------------------------------------------- */

%% game_over(+Board, -Winner, -Counts)
%
%  Succeeds when neither player has a legal move.
%  Winner is 'black', 'white', or 'draw'.
%  Counts = black_count-white_count
%
%  Mode: game_over(+,-,-)

game_over(Board, Winner, BlackCount-WhiteCount) :-
    valid_moves(Board, -1, []),
    valid_moves(Board,  1, []),
    count_pieces(Board, -1, BlackCount),
    count_pieces(Board,  1, WhiteCount),
    (BlackCount < WhiteCount -> Winner = black  % Fewer = wins in anti-reversi
   ; WhiteCount < BlackCount -> Winner = white
   ;                            Winner = draw
    ).


/* -------------------------------------------------------------------
   SECTION 10: HTTP Server (SWI-Prolog built-in)
   ------------------------------------------------------------------- */

:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_json)).
:- use_module(library(http/http_cors)).

:- set_setting(http:cors, [*]).

:- http_handler(root(.),           http_redirect(see_other, root(index)), []).
:- http_handler(root(api/move),        handle_move,        [method(post)]).
:- http_handler(root(api/valid_moves), handle_valid_moves, [method(post)]).
:- http_handler(root(api/game_over),   handle_game_over,   [method(post)]).
:- http_handler(root(api/init),        handle_init,        [method(post)]).

%% handle_init(+Request)
%  POST /api/init  {forbidden: [idx, ...]}
%  Returns the initial board state.
handle_init(Request) :-
    cors_enable,
    http_read_json_dict(Request, Data),
    ForbiddenAtom = Data.get(forbidden),
    (is_list(ForbiddenAtom) -> Forbidden = ForbiddenAtom ; Forbidden = []),
    initial_board(Forbidden, Board),
    reply_json_dict(_{board: Board, player: -1}).

%% handle_move(+Request)
%  POST /api/move  {board: [...], depth: 4, bot_player: -1}
%  Returns best move row/col and updated board.
handle_move(Request) :-
    cors_enable,
    http_read_json_dict(Request, Data),
    Board      = Data.board,
    Depth      = Data.get(depth),
    BotPlayer  = Data.get(bot_player),
    (var(Depth)     -> D = 4  ; D = Depth),
    (var(BotPlayer) -> BP = -1 ; BP = BotPlayer),
    minimax_ab(Board, BP, D, -1000000, 1000000, (R-C)-Score),
    make_move(Board, BP, R, C, NewBoard),
    reply_json_dict(_{row: R, col: C, score: Score, board: NewBoard}).

%% handle_valid_moves(+Request)
%  POST /api/valid_moves  {board: [...], player: -1|1}
handle_valid_moves(Request) :-
    cors_enable,
    http_read_json_dict(Request, Data),
    Board  = Data.board,
    Player = Data.player,
    valid_moves(Board, Player, Moves),
    maplist([Row-Col, _{row:Row, col:Col}]>>true, Moves, MoveDicts),
    reply_json_dict(_{moves: MoveDicts}).

%% handle_game_over(+Request)
%  POST /api/game_over  {board: [...]}
handle_game_over(Request) :-
    cors_enable,
    http_read_json_dict(Request, Data),
    Board = Data.board,
    (   game_over(Board, Winner, Black-White)
    ->  reply_json_dict(_{over: true,  winner: Winner,
                          black: Black, white: White})
    ;   count_pieces(Board, -1, B), count_pieces(Board, 1, W),
        reply_json_dict(_{over: false, black: B, white: W})
    ).


/* -------------------------------------------------------------------
   SECTION 11: Server Entry Point
   ------------------------------------------------------------------- */

%% start_server(+Port)
%  Launches the HTTP server on the given port.
%  Mode: start_server(+)

start_server(Port) :-
    http_server(http_dispatch, [port(Port)]),
    format("Anti-Reversi server running on http://localhost:~w~n", [Port]),
    thread_get_message(_).  % Block forever

:- initialization(start_server(8080), main).
