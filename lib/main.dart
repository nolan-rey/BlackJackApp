import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() {
  runApp(const BlackjackProApp());
}

class BlackjackProApp extends StatelessWidget {
  const BlackjackProApp({super.key});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF10B981),
        brightness: Brightness.dark,
      ),
      scaffoldBackgroundColor: const Color(0xFF060402),
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Blackjack Pro - Live Table',
      theme: theme,
      home: const BlackjackProHomePage(),
    );
  }
}

class BlackjackProHomePage extends StatefulWidget {
  const BlackjackProHomePage({super.key});

  @override
  State<BlackjackProHomePage> createState() => _BlackjackProHomePageState();
}

class _BlackjackProHomePageState extends State<BlackjackProHomePage> {
  static const int _maxPlayers = 6;

  int _tabIndex = 0;
  bool _setupPromptShown = false;

  double _startingBankroll = 1000;
  double _tableMinimum = 1;
  double _totalDecks = 6;
  ShoeEstimationMode _shoeMode = ShoeEstimationMode.precise;
  BetSizingMode _betSizingMode = BetSizingMode.aggressive;
  double _manualRemainingDecks = 3;

  final List<TablePlayer> _players = <TablePlayer>[];
  int _selectedPlayerId = 1;
  DealTarget _dealTarget = DealTarget.player;
  final List<CardRank> _dealerCards = <CardRank>[];
  RoundPhase _roundPhase = RoundPhase.initialDeal;
  int _initialDealCardsDealt = 0;
  int _currentTurnIndex = 0;
  bool _dealerHoleRevealed = false;
  bool _awaitingHitCard = false;
  bool _awaitingDoubleCard = false;

  int _runningCount = 0;
  int _cardsSeen = 0;
  final Map<CardRank, int> _seenByRank = <CardRank, int>{
    for (final CardRank rank in CardRank.values) rank: 0,
  };
  final List<DealEvent> _dealHistory = <DealEvent>[];
  final List<BankrollEvent> _bankrollHistory = <BankrollEvent>[];
  final PageController _playerPageController = PageController(
    viewportFraction: 0.92,
  );
  bool _playerFocusScheduled = false;
  int? _lastCenteredPlayerIndex;
  bool _handBetConfirmed = false;
  bool _betPromptScheduled = false;
  bool _resultPopupScheduled = false;
  double _lastMainBet = 10;

  @override
  void initState() {
    super.initState();
    _startNewSession(
      SessionConfig(
        startingBankroll: _startingBankroll,
        tableMinimum: _tableMinimum,
        totalDecks: _totalDecks,
        playerCount: 2,
        shoeMode: _shoeMode,
        betSizingMode: _betSizingMode,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_setupPromptShown) {
        _setupPromptShown = true;
        _openSessionSetup();
      }
    });
  }

  @override
  void dispose() {
    _playerPageController.dispose();
    super.dispose();
  }

  double get _totalCardsInShoe => _totalDecks * 52;

  double get _remainingCardsPrecise =>
      math.max(1.0, _totalCardsInShoe - _cardsSeen.toDouble());

  double get _remainingDecksPrecise => _remainingCardsPrecise / 52;

  double get _remainingDecksForCount {
    if (_shoeMode == ShoeEstimationMode.precise) {
      return math.max(0.25, _remainingDecksPrecise);
    }
    return _manualRemainingDecks.clamp(0.25, _totalDecks);
  }

  double get _trueCount => _runningCount / _remainingDecksForCount;

  double get _penetration => (_cardsSeen / _totalCardsInShoe).clamp(0.0, 1.0);

  CardRank? get _dealerUpCard =>
      _dealerCards.isEmpty ? null : _dealerCards.first;

  TablePlayer? get _mainPlayer {
    if (_players.isEmpty) {
      return null;
    }
    for (final TablePlayer player in _players) {
      if (player.id == 1) {
        return player;
      }
    }
    return _players.first;
  }

  bool _isMainPlayer(TablePlayer player) => _mainPlayer?.id == player.id;

  bool _isMainOwnedPlayer(TablePlayer player) {
    final TablePlayer? main = _mainPlayer;
    if (main == null) {
      return false;
    }
    return player.bankrollOwnerId == main.id;
  }

  TablePlayer _bankrollOwnerFor(TablePlayer player) {
    final int ownerId = player.bankrollOwnerId;
    for (final TablePlayer entry in _players) {
      if (entry.id == ownerId) {
        return entry;
      }
    }
    return player;
  }

  List<TablePlayer> get _turnOrder => _players
      .where((TablePlayer player) => player.bankroll > 0)
      .toList(growable: false);

  TablePlayer? get _currentTurnPlayer {
    final List<TablePlayer> order = _turnOrder;
    if (_currentTurnIndex < 0 || _currentTurnIndex >= order.length) {
      return null;
    }
    return order[_currentTurnIndex];
  }

  int get _targetPlayerPageIndex {
    if (_players.isEmpty) {
      return 0;
    }
    final int? preferredId = _roundPhase == RoundPhase.playerTurns
        ? _currentTurnPlayer?.id
        : _selectedPlayerId;
    if (preferredId == null) {
      return 0;
    }
    final int index = _players.indexWhere(
      (TablePlayer p) => p.id == preferredId,
    );
    return index >= 0 ? index : 0;
  }

  void _schedulePlayerAutoFocus() {
    if (_playerFocusScheduled) {
      return;
    }
    _playerFocusScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _playerFocusScheduled = false;
      if (!mounted || !_playerPageController.hasClients || _players.isEmpty) {
        return;
      }

      final int target = _targetPlayerPageIndex;
      if (target < 0 || target >= _players.length) {
        return;
      }

      final double currentPage =
          _playerPageController.page ??
          _playerPageController.initialPage.toDouble();
      if (_lastCenteredPlayerIndex == target &&
          (currentPage - target).abs() < 0.05) {
        return;
      }

      _lastCenteredPlayerIndex = target;
      _playerPageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  String get _phaseLabel {
    return switch (_roundPhase) {
      RoundPhase.initialDeal => 'Distribution initiale',
      RoundPhase.playerTurns => 'Tour des joueurs',
      RoundPhase.dealerTurn => 'Tour du croupier',
      RoundPhase.roundComplete => 'Main terminée',
    };
  }

  String get _currentReceiverLabel {
    switch (_roundPhase) {
      case RoundPhase.initialDeal:
        return _nextInitialReceiverLabel();
      case RoundPhase.playerTurns:
        final TablePlayer? player = _currentTurnPlayer;
        if (player == null) {
          return 'Aucun joueur actif';
        }
        if (_awaitingDoubleCard) {
          return '${player.name} (carte de double)';
        }
        if (_awaitingHitCard) {
          if (player.lastDecision == 'Split' && player.cards.length == 1) {
            return '${player.name} (carte de split)';
          }
          return '${player.name} (carte de hit)';
        }
        return '${player.name} (choisir action)';
      case RoundPhase.dealerTurn:
        if (_dealerCards.length < 2) {
          return 'Croupier (carte fermée)';
        }
        return 'Croupier';
      case RoundPhase.roundComplete:
        return 'Prêt pour main suivante';
    }
  }

  double get _sessionBankroll => _mainPlayer?.bankroll ?? 0;

  double get _sessionStartingBankroll => _mainPlayer?.startingBankroll ?? 0;

  double get _sessionProfit => _sessionBankroll - _sessionStartingBankroll;

  int get _totalHandsPlayed => _mainPlayer?.handsPlayed ?? 0;

  int get _totalWins =>
      (_mainPlayer?.wins ?? 0) + (_mainPlayer?.blackjacks ?? 0);

  double get _sessionRoi {
    if (_sessionStartingBankroll <= 0) {
      return 0;
    }
    return (_sessionProfit / _sessionStartingBankroll) * 100;
  }

  void _startNewSession(SessionConfig config) {
    _startingBankroll = config.startingBankroll;
    _tableMinimum = 1;
    _totalDecks = config.totalDecks;
    _shoeMode = config.shoeMode;
    _betSizingMode = config.betSizingMode;
    _manualRemainingDecks = (_totalDecks / 2).clamp(0.5, _totalDecks);

    _players
      ..clear()
      ..addAll(
        List<TablePlayer>.generate(config.playerCount, (int index) {
          final int id = index + 1;
          return TablePlayer(
            id: id,
            name: id == 1 ? 'Joueur 1' : 'Joueur $id',
            startingBankroll: _startingBankroll,
            bankroll: _startingBankroll,
            currentBet: 1,
            useAutoBet: id != 1,
          );
        }),
      );

    _selectedPlayerId = _players.first.id;
    _dealTarget = DealTarget.player;
    _bankrollHistory.clear();
    _lastMainBet = 1;
    _resetShoe();
  }

  Future<void> _openSessionSetup() async {
    double draftBankroll = _startingBankroll;
    double draftDecks = _totalDecks;
    int draftPlayers = _players.where((TablePlayer p) => !p.isSplitHand).length;
    if (draftPlayers == 0) {
      draftPlayers = 2;
    }
    ShoeEstimationMode draftMode = _shoeMode;
    BetSizingMode draftBetSizingMode = _betSizingMode;
    final TextEditingController bankrollController = TextEditingController(
      text: draftBankroll.toStringAsFixed(0),
    );

    final SessionConfig? config = await showModalBottomSheet<SessionConfig>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setModalState) {
            void updateBankrollDraft(double value) {
              final double normalized = math.max(1, value.floorToDouble());
              final String nextText = normalized.toStringAsFixed(0);
              setModalState(() {
                draftBankroll = normalized;
                bankrollController.value = TextEditingValue(
                  text: nextText,
                  selection: TextSelection.collapsed(offset: nextText.length),
                );
              });
            }

            Widget bankrollPresetChip(double amount) {
              final String label = '${amount.toStringAsFixed(0)}€';
              return InkWell(
                onTap: () => updateBankrollDraft(amount),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: Colors.white.withValues(alpha: 0.06),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFFE5E7EB),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              );
            }

            return Padding(
              padding: EdgeInsets.only(
                left: 14,
                right: 14,
                bottom: MediaQuery.of(context).viewInsets.bottom + 14,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F1714).withValues(alpha: 0.92),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: SafeArea(
                      top: false,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.of(context).size.height * 0.86,
                        ),
                        child: SingleChildScrollView(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                const Text(
                                  'Configurer la session',
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Définissez la table avant de lancer la partie live.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF9FB2A8),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                const Text(
                                  'Bankroll départ',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF9FB2A8),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: <Widget>[
                                    _circleControl(
                                      icon: Icons.remove,
                                      size: 30,
                                      iconSize: 17,
                                      onTap: () => updateBankrollDraft(
                                        draftBankroll - 10,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: TextField(
                                        controller: bankrollController,
                                        keyboardType: TextInputType.number,
                                        inputFormatters: <TextInputFormatter>[
                                          FilteringTextInputFormatter
                                              .digitsOnly,
                                        ],
                                        decoration: const InputDecoration(
                                          labelText: 'Montant bankroll (€)',
                                        ),
                                        onChanged: (String value) {
                                          final double? parsed =
                                              double.tryParse(value);
                                          if (parsed == null) {
                                            return;
                                          }
                                          setModalState(() {
                                            draftBankroll = math.max(
                                              1,
                                              parsed.floorToDouble(),
                                            );
                                          });
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    _circleControl(
                                      icon: Icons.add,
                                      size: 30,
                                      iconSize: 17,
                                      onTap: () => updateBankrollDraft(
                                        draftBankroll + 10,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: <Widget>[
                                    bankrollPresetChip(100),
                                    bankrollPresetChip(500),
                                    bankrollPresetChip(1000),
                                    bankrollPresetChip(2500),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                _sliderLabel(
                                  'Paquets total',
                                  _formatDeckCount(draftDecks),
                                ),
                                Slider(
                                  value: draftDecks,
                                  min: 1,
                                  max: 8,
                                  divisions: 14,
                                  onChanged: (double value) {
                                    setModalState(() {
                                      draftDecks = _roundToHalf(value);
                                    });
                                  },
                                ),
                                _sliderLabel(
                                  'Nombre de joueurs',
                                  '$draftPlayers',
                                ),
                                Slider(
                                  value: draftPlayers.toDouble(),
                                  min: 1,
                                  max: _maxPlayers.toDouble(),
                                  divisions: _maxPlayers - 1,
                                  onChanged: (double value) {
                                    setModalState(() {
                                      draftPlayers = value.round();
                                    });
                                  },
                                ),
                                const SizedBox(height: 6),
                                const Text(
                                  'Profil de mise conseillé',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF9FB2A8),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SegmentedButton<BetSizingMode>(
                                  style: ButtonStyle(
                                    visualDensity: const VisualDensity(
                                      horizontal: -2,
                                      vertical: -2,
                                    ),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  segments:
                                      const <ButtonSegment<BetSizingMode>>[
                                        ButtonSegment<BetSizingMode>(
                                          value: BetSizingMode.secure,
                                          label: Text('Sécurisé'),
                                        ),
                                        ButtonSegment<BetSizingMode>(
                                          value: BetSizingMode.balanced,
                                          label: Text('Équilibré'),
                                        ),
                                        ButtonSegment<BetSizingMode>(
                                          value: BetSizingMode.aggressive,
                                          label: Text('Agressif'),
                                        ),
                                      ],
                                  selected: <BetSizingMode>{draftBetSizingMode},
                                  onSelectionChanged:
                                      (Set<BetSizingMode> selection) {
                                        setModalState(() {
                                          draftBetSizingMode = selection.first;
                                        });
                                      },
                                ),
                                const SizedBox(height: 10),
                                const Text(
                                  'Mode estimation cartes restantes',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF9FB2A8),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SegmentedButton<ShoeEstimationMode>(
                                  segments:
                                      const <ButtonSegment<ShoeEstimationMode>>[
                                        ButtonSegment<ShoeEstimationMode>(
                                          value: ShoeEstimationMode.precise,
                                          label: Text('Précis'),
                                        ),
                                        ButtonSegment<ShoeEstimationMode>(
                                          value: ShoeEstimationMode.approximate,
                                          label: Text('Manuel'),
                                        ),
                                      ],
                                  selected: <ShoeEstimationMode>{draftMode},
                                  onSelectionChanged:
                                      (Set<ShoeEstimationMode> selection) {
                                        setModalState(() {
                                          draftMode = selection.first;
                                        });
                                      },
                                ),
                                const SizedBox(height: 16),
                                Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: OutlinedButton(
                                        onPressed: () {
                                          Navigator.of(context).pop();
                                        },
                                        child: const Text('Annuler'),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: FilledButton(
                                        onPressed: () {
                                          Navigator.of(context).pop(
                                            SessionConfig(
                                              startingBankroll: math.max(
                                                1,
                                                draftBankroll.floorToDouble(),
                                              ),
                                              tableMinimum: 1,
                                              totalDecks: draftDecks,
                                              playerCount: draftPlayers,
                                              shoeMode: draftMode,
                                              betSizingMode: draftBetSizingMode,
                                            ),
                                          );
                                        },
                                        child: const Text('Démarrer'),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );

    bankrollController.dispose();

    if (config == null) {
      return;
    }

    setState(() {
      _startNewSession(config);
    });
  }

  void _resetShoe() {
    _runningCount = 0;
    _cardsSeen = 0;
    _dealHistory.clear();
    for (final CardRank rank in CardRank.values) {
      _seenByRank[rank] = 0;
    }
    _prepareRoundState();
    _refreshAutoBets();
  }

  void _nextHand() {
    setState(() {
      _prepareRoundState();
    });
  }

  void _newShoe() {
    setState(() {
      _resetShoe();
      _manualRemainingDecks = (_totalDecks / 2).clamp(0.5, _totalDecks);
    });
  }

  void _prepareRoundState() {
    _players.removeWhere((TablePlayer player) => player.isSplitHand);
    _dealHistory.clear();
    _roundPhase = RoundPhase.initialDeal;
    _initialDealCardsDealt = 0;
    _currentTurnIndex = 0;
    _dealerHoleRevealed = false;
    _awaitingHitCard = false;
    _awaitingDoubleCard = false;
    _dealTarget = DealTarget.player;
    _dealerCards.clear();
    _handBetConfirmed = false;

    for (final TablePlayer player in _players) {
      player.cards.clear();
      player.turnCompleted = player.bankroll <= 0;
      player.surrendered = false;
      player.doubled = false;
      player.naturalBlackjack = false;
      player.lastDecision = '—';
      player.currentBet = _normalizeBet(player.currentBet, player.bankroll);
    }

    if (_turnOrder.isNotEmpty) {
      _selectedPlayerId = _turnOrder.first.id;
    } else if (_players.isNotEmpty) {
      _selectedPlayerId = _players.first.id;
    }

    _refreshAutoBets();
    _scheduleOpeningBetPrompt();
  }

  void _refreshAutoBets() {
    for (final TablePlayer player in _players) {
      if (player.useAutoBet) {
        player.currentBet = _recommendedBetForPlayer(player);
      }
    }
  }

  void _scheduleOpeningBetPrompt() {
    if (_betPromptScheduled ||
        !_setupPromptShown ||
        !(ModalRoute.of(context)?.isCurrent ?? true) ||
        _tabIndex != 0 ||
        _roundPhase != RoundPhase.initialDeal ||
        _initialDealCardsDealt > 0 ||
        _handBetConfirmed) {
      return;
    }
    final TablePlayer? player = _mainPlayer;
    if (player == null || player.bankroll <= 0) {
      _handBetConfirmed = true;
      return;
    }

    _betPromptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _betPromptScheduled = false;
      if (!mounted ||
          !(ModalRoute.of(context)?.isCurrent ?? true) ||
          _tabIndex != 0 ||
          _roundPhase != RoundPhase.initialDeal ||
          _initialDealCardsDealt > 0 ||
          _handBetConfirmed) {
        return;
      }
      await _openMainBetSheet();
    });
  }

  double _normalizeMainBet(double value, double bankroll) {
    if (bankroll <= 0) {
      return 0;
    }
    final double clamped = value.clamp(1.0, bankroll).toDouble();
    return clamped.floorToDouble();
  }

  Future<void> _openMainBetSheet() async {
    final TablePlayer? player = _mainPlayer;
    if (player == null || player.bankroll <= 0) {
      return;
    }

    double draftBet = _normalizeMainBet(
      _lastMainBet > 0 ? _lastMainBet : player.currentBet,
      player.bankroll,
    );
    final double suggestedBet = _normalizeMainBet(
      _recommendedBetForPlayer(player),
      player.bankroll,
    );
    final TextEditingController controller = TextEditingController(
      text: draftBet.toStringAsFixed(0),
    );

    final double? selected = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setModalState) {
            void applyDraft(double value) {
              final double next = _normalizeMainBet(value, player.bankroll);
              setModalState(() {
                draftBet = next;
                controller.text = next.toStringAsFixed(0);
              });
            }

            return Padding(
              padding: EdgeInsets.only(
                left: 14,
                right: 14,
                bottom: MediaQuery.of(context).viewInsets.bottom + 14,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F1714).withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            const Expanded(
                              child: Text(
                                'Mise Joueur 1',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const Icon(Icons.close_rounded),
                              visualDensity: const VisualDensity(
                                horizontal: -2,
                                vertical: -2,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Mise conseillée (TC): ${_money(suggestedBet)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFFFDE68A),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Profil actif: ${_betSizingMode.label}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF9FB2A8),
                          ),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          'Conseil uniquement, vous gardez le choix final.',
                          style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFF9FB2A8),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Bankroll disponible: ${_money(player.bankroll)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF9FB2A8),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            if (_lastMainBet <= player.bankroll &&
                                _lastMainBet >= 1)
                              _quickBetChip(
                                label: 'Même mise',
                                valueLabel: _money(_lastMainBet),
                                onTap: () => applyDraft(_lastMainBet),
                              ),
                            _quickBetChip(
                              label: 'Conseil TC',
                              valueLabel: _money(suggestedBet),
                              onTap: () => applyDraft(suggestedBet),
                            ),
                            _quickBetChip(
                              label: '25%',
                              valueLabel: _money(player.bankroll * 0.25),
                              onTap: () => applyDraft(player.bankroll * 0.25),
                            ),
                            _quickBetChip(
                              label: '50%',
                              valueLabel: _money(player.bankroll * 0.5),
                              onTap: () => applyDraft(player.bankroll * 0.5),
                            ),
                            _quickBetChip(
                              label: 'All-in',
                              valueLabel: _money(player.bankroll),
                              onTap: () => applyDraft(player.bankroll),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: <Widget>[
                            _circleControl(
                              icon: Icons.remove,
                              onTap: () => applyDraft(draftBet - 1),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: controller,
                                keyboardType: TextInputType.number,
                                inputFormatters: <TextInputFormatter>[
                                  FilteringTextInputFormatter.digitsOnly,
                                ],
                                decoration: const InputDecoration(
                                  labelText: 'Mise (€)',
                                ),
                                onChanged: (String value) {
                                  final double parsed =
                                      double.tryParse(value) ?? draftBet;
                                  applyDraft(parsed);
                                },
                              ),
                            ),
                            const SizedBox(width: 10),
                            _circleControl(
                              icon: Icons.add,
                              onTap: () => applyDraft(draftBet + 1),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () => Navigator.of(context).pop(),
                                child: const Text('Plus tard'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: FilledButton(
                                onPressed: draftBet >= 1
                                    ? () => Navigator.of(context).pop(draftBet)
                                    : null,
                                child: const Text('Confirmer'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );

    controller.dispose();

    if (!mounted) {
      return;
    }

    if (selected == null) {
      setState(() {
        final TablePlayer? main = _mainPlayer;
        if (main == null) {
          return;
        }
        main.currentBet = _normalizeMainBet(main.currentBet, main.bankroll);
        _lastMainBet = main.currentBet;
        _handBetConfirmed = true;
      });
      return;
    }

    setState(() {
      final TablePlayer? main = _mainPlayer;
      if (main == null) {
        return;
      }
      final double normalized = _normalizeMainBet(selected, main.bankroll);
      main.currentBet = normalized;
      _lastMainBet = normalized;
      _handBetConfirmed = true;
      _selectedPlayerId = main.id;
    });
  }

  Widget _quickBetChip({
    required String label,
    required String valueLabel,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: const Color(0xFF10B981).withValues(alpha: 0.16),
          border: Border.all(
            color: const Color(0xFF10B981).withValues(alpha: 0.45),
          ),
        ),
        child: Text(
          '$label • $valueLabel',
          style: const TextStyle(
            fontSize: 11,
            color: Color(0xFF86EFAC),
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  void _dealCard(CardRank rank) {
    if (_roundPhase == RoundPhase.roundComplete) {
      return;
    }
    if (_roundPhase == RoundPhase.initialDeal && !_handBetConfirmed) {
      _scheduleOpeningBetPrompt();
      return;
    }
    if (_roundPhase == RoundPhase.playerTurns &&
        !_awaitingHitCard &&
        !_awaitingDoubleCard) {
      return;
    }

    setState(() {
      _registerSeenCard(rank);

      switch (_roundPhase) {
        case RoundPhase.initialDeal:
          _assignDuringInitialDeal(rank);
          break;
        case RoundPhase.playerTurns:
          _assignDuringPlayerTurn(rank);
          break;
        case RoundPhase.dealerTurn:
          final RoundPhase phaseBefore = _roundPhase;
          final int initialBefore = _initialDealCardsDealt;
          final int turnIndexBefore = _currentTurnIndex;
          final bool dealerRevealBefore = _dealerHoleRevealed;
          final bool awaitingHitBefore = _awaitingHitCard;
          final bool awaitingDoubleBefore = _awaitingDoubleCard;
          final int selectedBefore = _selectedPlayerId;

          _dealerCards.add(rank);
          _dealHistory.insert(
            0,
            DealEvent(
              rank: rank,
              toDealer: true,
              playerId: null,
              phase: _roundPhase,
              phaseBefore: phaseBefore,
              initialDealCardsBefore: initialBefore,
              currentTurnIndexBefore: turnIndexBefore,
              dealerHoleRevealedBefore: dealerRevealBefore,
              awaitingHitBefore: awaitingHitBefore,
              awaitingDoubleBefore: awaitingDoubleBefore,
              selectedPlayerIdBefore: selectedBefore,
              timestamp: DateTime.now(),
            ),
          );
          final BlackjackHand dealer = BlackjackHand(cards: _dealerCards);
          if (_dealerCards.length >= 2 &&
              (dealer.isBust || dealer.bestTotal >= 17)) {
            _settleRoundInternal();
          }
          break;
        case RoundPhase.roundComplete:
          break;
      }

      if (_dealHistory.length > 500) {
        _dealHistory.removeRange(500, _dealHistory.length);
      }

      _refreshAutoBets();
    });
  }

  void _registerSeenCard(CardRank rank) {
    _runningCount += rank.hiLoValue;
    _cardsSeen += 1;
    _seenByRank[rank] = (_seenByRank[rank] ?? 0) + 1;
  }

  void _assignDuringInitialDeal(CardRank rank) {
    final List<TablePlayer> order = _turnOrder;
    if (order.isEmpty) {
      return;
    }
    final RoundPhase phaseBefore = _roundPhase;
    final int initialBefore = _initialDealCardsDealt;
    final int turnIndexBefore = _currentTurnIndex;
    final bool dealerRevealBefore = _dealerHoleRevealed;
    final bool awaitingHitBefore = _awaitingHitCard;
    final bool awaitingDoubleBefore = _awaitingDoubleCard;
    final int selectedBefore = _selectedPlayerId;

    final int playerCount = order.length;
    final int firstRoundCount = playerCount + 1;
    final int secondRoundStart = firstRoundCount;
    final int secondRoundEnd = firstRoundCount + playerCount;

    if (_initialDealCardsDealt < firstRoundCount) {
      final int position = _initialDealCardsDealt;
      if (position == playerCount) {
        _dealerCards.add(rank);
        _dealTarget = DealTarget.dealer;
        _dealHistory.insert(
          0,
          DealEvent(
            rank: rank,
            toDealer: true,
            playerId: null,
            phase: _roundPhase,
            phaseBefore: phaseBefore,
            initialDealCardsBefore: initialBefore,
            currentTurnIndexBefore: turnIndexBefore,
            dealerHoleRevealedBefore: dealerRevealBefore,
            awaitingHitBefore: awaitingHitBefore,
            awaitingDoubleBefore: awaitingDoubleBefore,
            selectedPlayerIdBefore: selectedBefore,
            timestamp: DateTime.now(),
          ),
        );
      } else {
        final TablePlayer player = order[position];
        final bool playerTurnBefore = player.turnCompleted;
        final bool surrenderedBefore = player.surrendered;
        final bool doubledBefore = player.doubled;
        final bool naturalBefore = player.naturalBlackjack;
        final String decisionBefore = player.lastDecision;

        player.cards.add(rank);
        _selectedPlayerId = player.id;
        _dealTarget = DealTarget.player;
        _dealHistory.insert(
          0,
          DealEvent(
            rank: rank,
            toDealer: false,
            playerId: player.id,
            phase: _roundPhase,
            phaseBefore: phaseBefore,
            initialDealCardsBefore: initialBefore,
            currentTurnIndexBefore: turnIndexBefore,
            dealerHoleRevealedBefore: dealerRevealBefore,
            awaitingHitBefore: awaitingHitBefore,
            awaitingDoubleBefore: awaitingDoubleBefore,
            selectedPlayerIdBefore: selectedBefore,
            playerTurnCompletedBefore: playerTurnBefore,
            playerSurrenderedBefore: surrenderedBefore,
            playerDoubledBefore: doubledBefore,
            playerNaturalBefore: naturalBefore,
            playerLastDecisionBefore: decisionBefore,
            timestamp: DateTime.now(),
          ),
        );
      }
    } else if (_initialDealCardsDealt < secondRoundEnd) {
      final int position = _initialDealCardsDealt - secondRoundStart;
      final TablePlayer player = order[position];
      final bool playerTurnBefore = player.turnCompleted;
      final bool surrenderedBefore = player.surrendered;
      final bool doubledBefore = player.doubled;
      final bool naturalBefore = player.naturalBlackjack;
      final String decisionBefore = player.lastDecision;

      player.cards.add(rank);
      _selectedPlayerId = player.id;
      _dealTarget = DealTarget.player;
      _dealHistory.insert(
        0,
        DealEvent(
          rank: rank,
          toDealer: false,
          playerId: player.id,
          phase: _roundPhase,
          phaseBefore: phaseBefore,
          initialDealCardsBefore: initialBefore,
          currentTurnIndexBefore: turnIndexBefore,
          dealerHoleRevealedBefore: dealerRevealBefore,
          awaitingHitBefore: awaitingHitBefore,
          awaitingDoubleBefore: awaitingDoubleBefore,
          selectedPlayerIdBefore: selectedBefore,
          playerTurnCompletedBefore: playerTurnBefore,
          playerSurrenderedBefore: surrenderedBefore,
          playerDoubledBefore: doubledBefore,
          playerNaturalBefore: naturalBefore,
          playerLastDecisionBefore: decisionBefore,
          timestamp: DateTime.now(),
        ),
      );
    }

    _initialDealCardsDealt += 1;

    if (_initialDealCardsDealt >= secondRoundEnd) {
      _startPlayerTurns();
    }
  }

  void _startPlayerTurns() {
    _roundPhase = RoundPhase.playerTurns;
    _currentTurnIndex = 0;
    _awaitingHitCard = false;
    _awaitingDoubleCard = false;
    _dealerHoleRevealed = false;

    for (final TablePlayer player in _turnOrder) {
      final BlackjackHand hand = BlackjackHand(cards: player.cards);
      if (player.cards.length == 2 && hand.bestTotal == 21) {
        player.naturalBlackjack = true;
        player.turnCompleted = true;
        player.lastDecision = 'Blackjack';
      }
    }

    _advanceToNextPlayer();
  }

  void _assignDuringPlayerTurn(CardRank rank) {
    final TablePlayer? player = _currentTurnPlayer;
    if (player == null) {
      _roundPhase = RoundPhase.dealerTurn;
      _dealerHoleRevealed = true;
      _dealTarget = DealTarget.dealer;
      return;
    }
    final RoundPhase phaseBefore = _roundPhase;
    final int initialBefore = _initialDealCardsDealt;
    final int turnIndexBefore = _currentTurnIndex;
    final bool dealerRevealBefore = _dealerHoleRevealed;
    final bool awaitingHitBefore = _awaitingHitCard;
    final bool awaitingDoubleBefore = _awaitingDoubleCard;
    final int selectedBefore = _selectedPlayerId;
    final bool playerTurnBefore = player.turnCompleted;
    final bool surrenderedBefore = player.surrendered;
    final bool doubledBefore = player.doubled;
    final bool naturalBefore = player.naturalBlackjack;
    final String decisionBefore = player.lastDecision;

    player.cards.add(rank);
    _dealHistory.insert(
      0,
      DealEvent(
        rank: rank,
        toDealer: false,
        playerId: player.id,
        phase: _roundPhase,
        phaseBefore: phaseBefore,
        initialDealCardsBefore: initialBefore,
        currentTurnIndexBefore: turnIndexBefore,
        dealerHoleRevealedBefore: dealerRevealBefore,
        awaitingHitBefore: awaitingHitBefore,
        awaitingDoubleBefore: awaitingDoubleBefore,
        selectedPlayerIdBefore: selectedBefore,
        playerTurnCompletedBefore: playerTurnBefore,
        playerSurrenderedBefore: surrenderedBefore,
        playerDoubledBefore: doubledBefore,
        playerNaturalBefore: naturalBefore,
        playerLastDecisionBefore: decisionBefore,
        timestamp: DateTime.now(),
      ),
    );

    final BlackjackHand hand = BlackjackHand(cards: player.cards);
    if (_awaitingDoubleCard) {
      _awaitingDoubleCard = false;
      _awaitingHitCard = false;
      player.turnCompleted = true;
      player.lastDecision = hand.isBust ? 'Double Bust' : 'Double';
      _currentTurnIndex += 1;
      _advanceToNextPlayer();
      return;
    }

    _awaitingHitCard = false;
    if (hand.isBust) {
      player.turnCompleted = true;
      player.lastDecision = 'Bust';
      _currentTurnIndex += 1;
      _advanceToNextPlayer();
      return;
    }

    if (hand.bestTotal == 21) {
      player.turnCompleted = true;
      player.lastDecision = 'Stand';
      _currentTurnIndex += 1;
      _advanceToNextPlayer();
      return;
    }

    player.lastDecision = 'Hit';
  }

  void _advanceToNextPlayer() {
    final List<TablePlayer> order = _turnOrder;
    while (_currentTurnIndex < order.length &&
        order[_currentTurnIndex].turnCompleted) {
      _currentTurnIndex += 1;
    }

    if (_currentTurnIndex >= order.length) {
      _roundPhase = RoundPhase.dealerTurn;
      _dealerHoleRevealed = true;
      _dealTarget = DealTarget.dealer;
      _awaitingHitCard = false;
      _awaitingDoubleCard = false;
      return;
    }

    final TablePlayer player = order[_currentTurnIndex];
    _selectedPlayerId = player.id;
    _dealTarget = DealTarget.player;
    _awaitingHitCard =
        player.cards.length == 1 && player.lastDecision == 'Split';
    _awaitingDoubleCard = false;
  }

  void _onPlayerAction(PlayerAction action) {
    if (_roundPhase != RoundPhase.playerTurns) {
      return;
    }
    final TablePlayer? player = _currentTurnPlayer;
    if (player == null) {
      return;
    }

    setState(() {
      switch (action) {
        case PlayerAction.hit:
          if (_awaitingHitCard || _awaitingDoubleCard) {
            break;
          }
          _awaitingHitCard = true;
          _awaitingDoubleCard = false;
          player.lastDecision = 'Hit';
          break;
        case PlayerAction.stand:
          if (_awaitingHitCard || _awaitingDoubleCard) {
            break;
          }
          player.turnCompleted = true;
          player.lastDecision = 'Stand';
          _awaitingHitCard = false;
          _awaitingDoubleCard = false;
          _currentTurnIndex += 1;
          _advanceToNextPlayer();
          break;
        case PlayerAction.doubleDown:
          if (_awaitingHitCard || _awaitingDoubleCard) {
            break;
          }
          final TablePlayer owner = _bankrollOwnerFor(player);
          if (player.cards.length == 2 &&
              owner.bankroll >=
                  _normalizeBet(player.currentBet, owner.bankroll)) {
            player.doubled = true;
            player.lastDecision = 'Double';
            _awaitingDoubleCard = true;
            _awaitingHitCard = false;
          }
          break;
        case PlayerAction.split:
          if (_awaitingHitCard || _awaitingDoubleCard) {
            break;
          }
          final BlackjackHand hand = BlackjackHand(cards: player.cards);
          final TablePlayer owner = _bankrollOwnerFor(player);
          if (player.cards.length == 2 &&
              hand.canSplit &&
              owner.bankroll >=
                  _normalizeBet(player.currentBet, owner.bankroll)) {
            final int nextId = _players.isEmpty
                ? 1
                : _players
                          .map((TablePlayer entry) => entry.id)
                          .reduce(math.max) +
                      1;
            final int ownerId = player.bankrollOwnerId;
            final int insertionIndex = _players.indexWhere(
              (TablePlayer entry) => entry.id == player.id,
            );
            final CardRank firstCard = player.cards.first;
            final CardRank secondCard = player.cards.last;
            final String splitLabel = owner.id == player.id
                ? '${player.name} Split'
                : player.name;
            final TablePlayer splitHandPlayer =
                TablePlayer(
                    id: nextId,
                    name: splitLabel,
                    startingBankroll: owner.startingBankroll,
                    bankroll: owner.bankroll,
                    currentBet: _normalizeBet(
                      player.currentBet,
                      owner.bankroll,
                    ),
                    useAutoBet: false,
                    turnCompleted: false,
                    splitFromPlayerId: ownerId,
                  )
                  ..cards.add(secondCard)
                  ..lastDecision = 'Split';

            player.cards
              ..clear()
              ..add(firstCard);
            player.doubled = false;
            player.naturalBlackjack = false;
            player.turnCompleted = false;
            player.lastDecision = 'Split';

            if (insertionIndex >= 0) {
              _players.insert(insertionIndex + 1, splitHandPlayer);
            } else {
              _players.add(splitHandPlayer);
            }
            _awaitingHitCard = true;
            _awaitingDoubleCard = false;
          }
          break;
      }
    });
  }

  bool get _canSettleRound {
    if (_roundPhase != RoundPhase.dealerTurn || _dealerCards.length < 2) {
      return false;
    }
    final BlackjackHand dealer = BlackjackHand(cards: _dealerCards);
    return dealer.isBust || dealer.bestTotal >= 17;
  }

  void _settleRoundAutomatically() {
    if (_roundPhase != RoundPhase.dealerTurn) {
      return;
    }
    if (!_canSettleRound) {
      return;
    }

    setState(() {
      _settleRoundInternal();
    });
  }

  void _settleRoundInternal() {
    final BlackjackHand dealer = BlackjackHand(cards: _dealerCards);
    final bool dealerBlackjack =
        dealer.bestTotal == 21 && _dealerCards.length == 2;
    final TablePlayer? main = _mainPlayer;
    final double mainBankrollAtStart = main?.bankroll ?? 0;
    HandOutcome? popupOutcome;
    double popupDelta = 0;
    double popupBet = 0;
    bool popupBust = false;
    bool mainHasHands = false;
    bool mainHasBlackjackWin = false;

    for (final TablePlayer player in _turnOrder) {
      final BlackjackHand hand = BlackjackHand(cards: player.cards);
      final TablePlayer owner = _bankrollOwnerFor(player);
      final bool isMainOwned = main != null && owner.id == main.id;
      final double baseBet = isMainOwned
          ? _normalizeBet(player.currentBet, mainBankrollAtStart)
          : 0;
      final double effectiveBet = baseBet * (player.doubled ? 2 : 1);
      double delta = 0;
      player.turnCompleted = true;
      if (isMainOwned) {
        mainHasHands = true;
        if (hand.isBust) {
          popupBust = true;
        }
      }

      if (player.surrendered) {
        delta = -baseBet / 2;
        if (isMainOwned) {
          owner.losses += 1;
        }
      } else if (player.naturalBlackjack && !dealerBlackjack) {
        delta = baseBet * 1.5;
        if (isMainOwned) {
          owner.blackjacks += 1;
          mainHasBlackjackWin = true;
        }
      } else if (player.naturalBlackjack && dealerBlackjack) {
        delta = 0;
        if (isMainOwned) {
          owner.pushes += 1;
        }
      } else if (hand.isBust) {
        delta = -effectiveBet;
        if (isMainOwned) {
          owner.losses += 1;
        }
      } else if (dealer.isBust) {
        delta = effectiveBet;
        if (isMainOwned) {
          owner.wins += 1;
        }
      } else if (hand.bestTotal > dealer.bestTotal) {
        delta = effectiveBet;
        if (isMainOwned) {
          owner.wins += 1;
        }
      } else if (hand.bestTotal < dealer.bestTotal) {
        delta = -effectiveBet;
        if (isMainOwned) {
          owner.losses += 1;
        }
      } else {
        delta = 0;
        if (isMainOwned) {
          owner.pushes += 1;
        }
      }

      if (isMainOwned) {
        owner.bankroll = math.max(0, owner.bankroll + delta);
        owner.currentBet = _normalizeBet(owner.currentBet, owner.bankroll);
        popupDelta += delta;
        popupBet += effectiveBet;
      }
    }

    if (mainHasHands && main != null) {
      popupOutcome = _deltaToOutcome(
        popupDelta,
        mainHasBlackjackWin && popupDelta > 0,
      );
      _bankrollHistory.insert(
        0,
        BankrollEvent(
          playerId: main.id,
          playerName: main.name,
          outcome: popupOutcome,
          bet: popupBet,
          delta: popupDelta,
          timestamp: DateTime.now(),
        ),
      );
    }

    if (_bankrollHistory.length > 200) {
      _bankrollHistory.removeRange(200, _bankrollHistory.length);
    }

    _roundPhase = RoundPhase.roundComplete;
    _dealerHoleRevealed = true;
    _awaitingHitCard = false;
    _awaitingDoubleCard = false;
    _dealTarget = DealTarget.dealer;

    if (popupOutcome != null) {
      _scheduleMainResultPopup(
        outcome: popupOutcome,
        delta: popupDelta,
        bet: popupBet,
        playerBust: popupBust && popupDelta < 0,
      );
    }
  }

  HandOutcome _deltaToOutcome(double delta, bool blackjackWin) {
    if (blackjackWin) {
      return HandOutcome.blackjack;
    }
    if (delta > 0) {
      return HandOutcome.win;
    }
    if (delta < 0) {
      return HandOutcome.lose;
    }
    return HandOutcome.push;
  }

  void _scheduleMainResultPopup({
    required HandOutcome outcome,
    required double delta,
    required double bet,
    required bool playerBust,
  }) {
    if (_resultPopupScheduled) {
      return;
    }
    _resultPopupScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _resultPopupScheduled = false;
      if (!mounted) {
        return;
      }

      final String title;
      final Color accent;
      if (playerBust) {
        title = 'BUST';
        accent = const Color(0xFFEF4444);
      } else {
        title = switch (outcome) {
          HandOutcome.win => 'WIN',
          HandOutcome.lose => 'LOSE',
          HandOutcome.push => 'PUSH',
          HandOutcome.blackjack => 'BLACKJACK',
        };
        accent = switch (outcome) {
          HandOutcome.win || HandOutcome.blackjack => const Color(0xFF10B981),
          HandOutcome.lose => const Color(0xFFEF4444),
          HandOutcome.push => const Color(0xFFFBBF24),
        };
      }

      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (BuildContext context) {
          return Dialog(
            backgroundColor: const Color(0xFF0F1714),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: accent.withValues(alpha: 0.5)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: accent,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Mise: ${_money(bet)}',
                    style: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFFD1D5DB),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Résultat bankroll: ${_signedMoney(delta)}',
                    style: TextStyle(
                      fontSize: 16,
                      color: delta >= 0
                          ? const Color(0xFF86EFAC)
                          : const Color(0xFFFCA5A5),
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        _nextHand();
                      },
                      child: const Text('Main suivante'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    });
  }

  void _skipCurrentPlayer() {
    if (_roundPhase != RoundPhase.playerTurns) {
      return;
    }
    final TablePlayer? player = _currentTurnPlayer;
    if (player == null) {
      return;
    }
    setState(() {
      player.turnCompleted = true;
      player.lastDecision = 'Stand';
      _awaitingHitCard = false;
      _awaitingDoubleCard = false;
      _currentTurnIndex += 1;
      _advanceToNextPlayer();
    });
  }

  String _nextInitialReceiverLabel() {
    final List<TablePlayer> order = _turnOrder;
    if (order.isEmpty) {
      return 'Aucun joueur';
    }
    final int playerCount = order.length;
    final int firstRoundCount = playerCount + 1;
    if (_initialDealCardsDealt < firstRoundCount) {
      final int position = _initialDealCardsDealt;
      if (position == playerCount) {
        return 'Croupier';
      }
      return order[position].name;
    }
    final int secondRoundPosition = _initialDealCardsDealt - firstRoundCount;
    if (secondRoundPosition >= 0 && secondRoundPosition < playerCount) {
      return order[secondRoundPosition].name;
    }
    return 'Fin distribution';
  }

  void _undoLastCard() {
    if (_dealHistory.isEmpty) {
      return;
    }
    if (_dealHistory.first.phase == RoundPhase.roundComplete) {
      return;
    }

    setState(() {
      final DealEvent event = _dealHistory.removeAt(0);
      if (event.toDealer) {
        _removeLastOccurrence(_dealerCards, event.rank);
      } else if (event.playerId != null) {
        for (final TablePlayer player in _players) {
          if (player.id == event.playerId) {
            _removeLastOccurrence(player.cards, event.rank);
            break;
          }
        }
      }

      _runningCount -= event.rank.hiLoValue;
      _cardsSeen = math.max(0, _cardsSeen - 1);
      _seenByRank[event.rank] = math.max(0, (_seenByRank[event.rank] ?? 0) - 1);

      _roundPhase = event.phaseBefore;
      _initialDealCardsDealt = event.initialDealCardsBefore;
      _currentTurnIndex = event.currentTurnIndexBefore;
      _dealerHoleRevealed = event.dealerHoleRevealedBefore;
      _awaitingHitCard = event.awaitingHitBefore;
      _awaitingDoubleCard = event.awaitingDoubleBefore;
      _selectedPlayerId = event.selectedPlayerIdBefore;

      if (event.playerId != null) {
        for (final TablePlayer player in _players) {
          if (player.id == event.playerId) {
            if (event.playerTurnCompletedBefore != null) {
              player.turnCompleted = event.playerTurnCompletedBefore!;
            }
            if (event.playerSurrenderedBefore != null) {
              player.surrendered = event.playerSurrenderedBefore!;
            }
            if (event.playerDoubledBefore != null) {
              player.doubled = event.playerDoubledBefore!;
            }
            if (event.playerNaturalBefore != null) {
              player.naturalBlackjack = event.playerNaturalBefore!;
            }
            if (event.playerLastDecisionBefore != null) {
              player.lastDecision = event.playerLastDecisionBefore!;
            }
            break;
          }
        }
      }

      _syncTargetFromPhase();
      _refreshAutoBets();
    });
  }

  void _syncTargetFromPhase() {
    if (_roundPhase == RoundPhase.initialDeal) {
      final List<TablePlayer> order = _turnOrder;
      if (order.isEmpty) {
        _dealTarget = DealTarget.dealer;
        return;
      }
      final int playerCount = order.length;
      final int firstRoundCount = playerCount + 1;
      if (_initialDealCardsDealt < firstRoundCount) {
        final int position = _initialDealCardsDealt;
        if (position == playerCount) {
          _dealTarget = DealTarget.dealer;
        } else {
          _dealTarget = DealTarget.player;
          _selectedPlayerId = order[position].id;
        }
      } else if (_initialDealCardsDealt < firstRoundCount + playerCount) {
        final int secondRoundPosition =
            _initialDealCardsDealt - firstRoundCount;
        _dealTarget = DealTarget.player;
        _selectedPlayerId = order[secondRoundPosition].id;
      } else {
        _dealTarget = DealTarget.dealer;
      }
      return;
    }

    if (_roundPhase == RoundPhase.playerTurns) {
      _dealTarget = DealTarget.player;
      final TablePlayer? player = _currentTurnPlayer;
      if (player != null) {
        _selectedPlayerId = player.id;
      }
      return;
    }

    _dealTarget = DealTarget.dealer;
  }

  void _removeLastOccurrence(List<CardRank> cards, CardRank rank) {
    for (int i = cards.length - 1; i >= 0; i--) {
      if (cards[i] == rank) {
        cards.removeAt(i);
        return;
      }
    }
  }

  void _toggleAutoBet(int playerId) {
    setState(() {
      for (final TablePlayer player in _players) {
        if (player.id == playerId) {
          player.useAutoBet = !player.useAutoBet;
          if (player.useAutoBet) {
            player.currentBet = _recommendedBetForPlayer(player);
          }
          break;
        }
      }
    });
  }

  void _adjustBet(int playerId, int step) {
    setState(() {
      for (final TablePlayer player in _players) {
        if (player.id == playerId) {
          if (player.useAutoBet) {
            player.useAutoBet = false;
          }
          final double delta = step.toDouble();
          player.currentBet = _normalizeBet(
            player.currentBet + delta,
            player.bankroll,
          );
          break;
        }
      }
    });
  }

  void _removePlayer(int playerId) {
    final int seatCount = _players
        .where((TablePlayer player) => !player.isSplitHand)
        .length;
    if (seatCount <= 1 || _mainPlayer?.id == playerId) {
      return;
    }

    setState(() {
      final Set<int> idsToRemove = <int>{playerId};
      for (final TablePlayer player in _players) {
        if (player.splitFromPlayerId == playerId) {
          idsToRemove.add(player.id);
        }
      }
      _players.removeWhere(
        (TablePlayer player) => idsToRemove.contains(player.id),
      );
      _dealHistory.removeWhere(
        (DealEvent event) =>
            event.playerId != null && idsToRemove.contains(event.playerId),
      );
      _bankrollHistory.removeWhere(
        (BankrollEvent event) => idsToRemove.contains(event.playerId),
      );
      if (_players.every(
        (TablePlayer player) => player.id != _selectedPlayerId,
      )) {
        _selectedPlayerId = _players.first.id;
      }
      if (_dealTarget == DealTarget.player &&
          _players.every(
            (TablePlayer player) => player.id != _selectedPlayerId,
          )) {
        _dealTarget = DealTarget.dealer;
      }
      if (_roundPhase == RoundPhase.playerTurns) {
        _advanceToNextPlayer();
      }
    });
  }

  void _addPlayer() {
    final int seatCount = _players
        .where((TablePlayer player) => !player.isSplitHand)
        .length;
    if (seatCount >= _maxPlayers) {
      return;
    }
    final int nextId = _players.isEmpty
        ? 1
        : _players.map((TablePlayer player) => player.id).reduce(math.max) + 1;
    setState(() {
      final bool joinsNextHandOnly =
          _roundPhase != RoundPhase.initialDeal || _initialDealCardsDealt > 0;
      _players.add(
        TablePlayer(
          id: nextId,
          name: 'Joueur $nextId',
          startingBankroll: _startingBankroll,
          bankroll: _startingBankroll,
          currentBet: _tableMinimum,
          useAutoBet: true,
          turnCompleted: joinsNextHandOnly,
        ),
      );
      if (_players.length == 1) {
        _selectedPlayerId = nextId;
      }
      _refreshAutoBets();
    });
  }

  double _normalizeBet(double value, double bankroll) {
    const double minBet = 1;
    if (bankroll <= 0) {
      return 0;
    }
    if (bankroll < minBet) {
      return bankroll;
    }
    final double clamped = value.clamp(minBet, bankroll).toDouble();
    final double stepped = clamped.roundToDouble();
    return stepped.clamp(minBet, bankroll).toDouble();
  }

  double _recommendedBetForPlayer(TablePlayer player) {
    if (player.bankroll <= 0) {
      return 0;
    }

    final double unit = math.max(
      _tableMinimum,
      player.bankroll * _betSizingMode.unitPercent,
    );
    final double multiplier = _betSizingMode.multiplierForTrueCount(_trueCount);
    final double riskCap = math.max(
      _tableMinimum,
      player.bankroll * _betSizingMode.riskCapPercent,
    );
    return _normalizeBet(math.min(unit * multiplier, riskCap), player.bankroll);
  }

  StrategyRecommendation? _recommendationFor(TablePlayer player) {
    final CardRank? dealerUpCard = _dealerUpCard;
    if (dealerUpCard == null || player.cards.isEmpty) {
      return null;
    }

    final BlackjackHand hand = BlackjackHand(cards: player.cards);
    if (hand.isBust) {
      return null;
    }

    return BlackjackStrategyEngine.recommend(
      hand: hand,
      dealerUpCard: dealerUpCard,
      trueCount: _trueCount,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: <Widget>[
          const Positioned.fill(child: CasinoBackground()),
          SafeArea(
            bottom: false,
            child: Column(
              children: <Widget>[
                _buildTopAppBar(),
                Expanded(
                  child: IndexedStack(
                    index: _tabIndex,
                    children: <Widget>[
                      _buildPlayScreen(),
                      _buildStatsScreen(),
                      _buildGuideScreen(),
                      _buildProfileScreen(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: _buildBottomNavigation(),
    );
  }

  Widget _buildTopAppBar() {
    return GlassPanel(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: const EdgeInsets.fromLTRB(9, 5, 9, 5),
      borderRadius: 14,
      child: Row(
        children: <Widget>[
          const Icon(Icons.casino_rounded, color: Color(0xFF10B981), size: 19),
          const SizedBox(width: 5),
          const Expanded(
            child: Text(
              'Blackjack Pro - Live Table',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xFF10B981).withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: const Color(0xFF10B981).withValues(alpha: 0.4),
              ),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _PulseDot(),
                SizedBox(width: 5),
                Text(
                  'LIVE',
                  style: TextStyle(
                    fontSize: 9,
                    color: Color(0xFF10B981),
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 2),
          IconButton(
            onPressed: _openSessionSetup,
            visualDensity: const VisualDensity(horizontal: -3, vertical: -3),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
    );
  }

  Widget _buildPlayScreen() {
    _schedulePlayerAutoFocus();
    _scheduleOpeningBetPrompt();

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double totalHeight = constraints.maxHeight;
        final bool compact = totalHeight < 820;
        const bool compactHeader = true;
        const bool ultraHeader = true;

        double headerHeight = (totalHeight * (compact ? 0.13 : 0.15)).clamp(
          64.0,
          136.0,
        );
        double bottomHeight = (totalHeight * (compact ? 0.28 : 0.27)).clamp(
          162.0,
          280.0,
        );
        const double minTableHeight = 300;

        final double requiredMin = headerHeight + bottomHeight + minTableHeight;
        if (requiredMin > totalHeight) {
          final double overflow = requiredMin - totalHeight;
          final double bottomReducible = math.max(0, bottomHeight - 142);
          final double reduceBottom = math.min(overflow, bottomReducible);
          bottomHeight -= reduceBottom;

          final double remainingOverflow = overflow - reduceBottom;
          if (remainingOverflow > 0) {
            final double headerReducible = math.max(0, headerHeight - 56);
            headerHeight -= math.min(remainingOverflow, headerReducible);
          }
        }

        final double tableHeight = math.max(
          minTableHeight,
          totalHeight - headerHeight - bottomHeight,
        );

        return Column(
          children: <Widget>[
            SizedBox(
              height: headerHeight,
              child: _buildMetricHeader(
                compact: compactHeader,
                ultraCompact: ultraHeader,
              ),
            ),
            SizedBox(
              height: tableHeight,
              child: _buildPlayMainArea(compact: compact),
            ),
            SizedBox(
              height: bottomHeight,
              child: _buildBottomInteractionPanel(compact: compact),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPlayMainArea({required bool compact}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 0, 12, compact ? 6 : 8),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(compact ? 24 : 28),
          gradient: const RadialGradient(
            center: Alignment.topCenter,
            radius: 1.7,
            colors: <Color>[
              Color(0xFF14532D),
              Color(0xFF0B3A21),
              Color(0xFF062215),
            ],
          ),
          border: Border.all(
            color: const Color(0xFFFBBF24).withValues(alpha: 0.24),
            width: 1.2,
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Stack(
          children: <Widget>[
            Positioned(
              left: 10,
              right: 10,
              top: compact ? 24 : 30,
              child: IgnorePointer(
                child: Container(
                  height: compact ? 120 : 150,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: const Color(0xFFFBBF24).withValues(alpha: 0.20),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 30,
              right: 30,
              top: compact ? 46 : 56,
              child: IgnorePointer(
                child: Container(
                  height: compact ? 90 : 110,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: const Color(0xFFFBBF24).withValues(alpha: 0.10),
                    ),
                  ),
                ),
              ),
            ),
            Column(
              children: <Widget>[
                SizedBox(height: compact ? 8 : 10),
                _buildDealerSection(compact: compact),
                SizedBox(height: compact ? 6 : 8),
                Expanded(child: _buildPlayerCarousel(compact: compact)),
                _buildGlobalControls(compact: compact),
                SizedBox(height: compact ? 6 : 8),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetricHeader({
    required bool compact,
    required bool ultraCompact,
  }) {
    final Color rcColor = _runningCount >= 0
        ? const Color(0xFF10B981)
        : const Color(0xFFEF4444);
    final Color tcColor = _trueCount >= 0
        ? const Color(0xFF10B981)
        : const Color(0xFFEF4444);

    return GlassPanel(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: EdgeInsets.fromLTRB(
        10,
        ultraCompact ? 5 : (compact ? 8 : 10),
        10,
        ultraCompact ? 5 : (compact ? 8 : 10),
      ),
      borderRadius: 14,
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _metricCell(
                  label: 'RC',
                  value: _signed(_runningCount.toDouble(), 0),
                  color: rcColor,
                  compact: compact,
                ),
              ),
              Expanded(
                flex: 2,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: const Color(0xFF10B981).withValues(alpha: 0.12),
                    border: Border.all(
                      color: const Color(0xFF10B981).withValues(alpha: 0.38),
                    ),
                  ),
                  child: Column(
                    children: <Widget>[
                      const Text(
                        'TRUE COUNT',
                        style: TextStyle(
                          fontSize: 10,
                          color: Color(0xFF10B981),
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.1,
                        ),
                      ),
                      Text(
                        _signed(_trueCount, 1),
                        style: TextStyle(
                          fontSize: ultraCompact ? 20 : (compact ? 24 : 30),
                          height: 1.0,
                          color: tcColor,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: _metricCell(
                  label: 'VUES',
                  value: '$_cardsSeen',
                  color: const Color(0xFFF9FAFB),
                  compact: compact,
                ),
              ),
              Expanded(
                child: _metricCell(
                  label: 'PEN',
                  value: '${(_penetration * 100).toStringAsFixed(0)}%',
                  color: const Color(0xFFF9FAFB),
                  compact: compact,
                ),
              ),
            ],
          ),
          SizedBox(height: ultraCompact ? 3 : (compact ? 6 : 8)),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              minHeight: ultraCompact ? 3 : (compact ? 3.5 : 4),
              value: _penetration,
              backgroundColor: Colors.white.withValues(alpha: 0.09),
              color: const Color(0xFF10B981),
            ),
          ),
          SizedBox(height: ultraCompact ? 2 : (compact ? 4 : 8)),
          if (ultraCompact)
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '${_formatDeckCount(_remainingDecksForCount)} decks • $_phaseLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 9,
                      color: Color(0xFF10B981),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _currentReceiverLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 9,
                      color: Color(0xFFE5E7EB),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            )
          else if (compact)
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Decks: ${_formatDeckCount(_remainingDecksForCount)} • $_phaseLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10,
                      color: Color(0xFF10B981),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _currentReceiverLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 10,
                      color: Color(0xFFE5E7EB),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            )
          else ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Decks restants: ${_formatDeckCount(_remainingDecksForCount)}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFFAFC4BA),
                    ),
                  ),
                ),
                SegmentedButton<ShoeEstimationMode>(
                  style: ButtonStyle(
                    visualDensity: const VisualDensity(
                      horizontal: -3,
                      vertical: -3,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  segments: const <ButtonSegment<ShoeEstimationMode>>[
                    ButtonSegment<ShoeEstimationMode>(
                      value: ShoeEstimationMode.precise,
                      label: Text('Auto'),
                    ),
                    ButtonSegment<ShoeEstimationMode>(
                      value: ShoeEstimationMode.approximate,
                      label: Text('Manuel'),
                    ),
                  ],
                  selected: <ShoeEstimationMode>{_shoeMode},
                  onSelectionChanged: (Set<ShoeEstimationMode> value) {
                    setState(() {
                      _shoeMode = value.first;
                      _refreshAutoBets();
                    });
                  },
                ),
              ],
            ),
            if (_shoeMode == ShoeEstimationMode.approximate) ...<Widget>[
              const SizedBox(height: 2),
              Slider(
                value: _manualRemainingDecks.clamp(0.5, _totalDecks),
                min: 0.5,
                max: _totalDecks,
                divisions: math.max(1, (_totalDecks * 2).round() - 1),
                onChanged: (double value) {
                  setState(() {
                    _manualRemainingDecks = _roundToHalf(value);
                    _refreshAutoBets();
                  });
                },
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Phase: $_phaseLabel',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF10B981),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    'Actif: $_currentReceiverLabel',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFFE5E7EB),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _metricCell({
    required String label,
    required String value,
    required Color color,
    required bool compact,
  }) {
    return Column(
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(
            fontSize: 9,
            color: Color(0xFF9CA3AF),
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: compact ? 16 : 20,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _buildDealerSection({required bool compact}) {
    final BlackjackHand dealerHand = BlackjackHand(cards: _dealerCards);
    final bool hideHole = !_dealerHoleRevealed && _dealerCards.length > 1;
    final double cardWidth = compact ? 48 : 58;
    final double cardHeight = compact ? 70 : 84;

    return Column(
      children: <Widget>[
        const Text(
          'CROUPIER',
          style: TextStyle(
            color: Color(0xFF6B7280),
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 6),
        if (_dealerCards.isEmpty)
          _ghostCard()
        else
          Wrap(
            spacing: 6,
            children: List<Widget>.generate(_dealerCards.length, (int index) {
              if (index == 1 && hideHole) {
                return _hiddenDealerCard(width: cardWidth, height: cardHeight);
              }
              return _playingCard(
                rank: _dealerCards[index],
                width: cardWidth,
                height: cardHeight,
              );
            }),
          ),
        const SizedBox(height: 5),
        Text(
          _dealerCards.isEmpty
              ? 'Aucune carte visible'
              : hideHole
              ? 'Total: ? (carte cachée)'
              : (_roundPhase == RoundPhase.playerTurns &&
                    _dealerCards.length == 1)
              ? 'Carte fermée à saisir en fin de tour'
              : 'Total: ${dealerHand.bestTotal}${dealerHand.isSoft ? ' soft' : ''}',
          style: TextStyle(
            fontSize: compact ? 11 : 12,
            color: const Color(0xFF9FB2A8),
          ),
        ),
      ],
    );
  }

  Widget _ghostCard() {
    return Container(
      width: 58,
      height: 84,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: Colors.white.withValues(alpha: 0.06),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.12),
          style: BorderStyle.solid,
        ),
      ),
      child: const Center(
        child: Text(
          '?',
          style: TextStyle(
            color: Color(0xFF9CA3AF),
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _hiddenDealerCard({required double width, required double height}) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        gradient: const LinearGradient(
          colors: <Color>[Color(0xFF1F2937), Color(0xFF0F172A)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
      ),
      child: const Center(
        child: Icon(Icons.help_outline_rounded, color: Color(0xFF94A3B8)),
      ),
    );
  }

  Widget _buildPlayerCarousel({required bool compact}) {
    final int seatCount = _players
        .where((TablePlayer player) => !player.isSplitHand)
        .length;
    final int itemCount = _players.length + (seatCount < _maxPlayers ? 1 : 0);
    return PageView.builder(
      controller: _playerPageController,
      padEnds: true,
      itemCount: itemCount,
      onPageChanged: (int page) {
        if (page >= _players.length) {
          return;
        }
        final int id = _players[page].id;
        if (id == _selectedPlayerId) {
          return;
        }
        setState(() {
          _selectedPlayerId = id;
        });
      },
      itemBuilder: (BuildContext context, int index) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: index >= _players.length
              ? _buildAddPlayerCard()
              : _buildPlayerPanel(_players[index], compact: compact),
        );
      },
    );
  }

  Widget _buildAddPlayerCard() {
    return InkWell(
      onTap: _addPlayer,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: Colors.white.withValues(alpha: 0.03),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.15),
            style: BorderStyle.solid,
          ),
        ),
        child: const Center(
          child: Text(
            'Position vide\nTapoter pour ajouter\n(actif main suivante)',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFF6B7280),
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPlayerPanel(TablePlayer player, {required bool compact}) {
    final bool turnActive =
        _roundPhase == RoundPhase.playerTurns &&
        _currentTurnPlayer?.id == player.id;
    final bool active = turnActive || _selectedPlayerId == player.id;
    final TablePlayer bankrollOwner = _bankrollOwnerFor(player);
    final BlackjackHand hand = BlackjackHand(cards: player.cards);
    final StrategyRecommendation? recommendation = _recommendationFor(player);
    final String totalText = player.cards.isEmpty
        ? '-'
        : hand.isBust
        ? '${hand.bestTotal} bust'
        : '${hand.bestTotal}${hand.isSoft ? ' soft' : ''}';
    final bool isMain = _isMainPlayer(player);
    final bool isMainOwned = _isMainOwnedPlayer(player);
    final Color recommendationColor = _actionColor(recommendation?.action);
    final String recommendationLabel = recommendation == null
        ? 'EN ATTENTE'
        : recommendation.action.shortLabel;

    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedPlayerId = player.id;
        });
      },
      child: GlassPanel(
        borderRadius: 20,
        borderColor: active
            ? const Color(0xFF10B981).withValues(alpha: 0.55)
            : Colors.white.withValues(alpha: 0.10),
        padding: EdgeInsets.fromLTRB(
          compact ? 10 : 12,
          10,
          compact ? 10 : 12,
          10,
        ),
        foreground: Row(
          children: <Widget>[
            AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 3,
              decoration: BoxDecoration(
                color: active ? const Color(0xFF10B981) : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  if (constraints.maxHeight < 112) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                '${player.name} • $totalText',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              isMainOwned ? _money(player.currentBet) : 'TABLE',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Color(0xFFFBBF24),
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          height: 24,
                          child: player.cards.isEmpty
                              ? const Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    'Aucune carte',
                                    style: TextStyle(
                                      color: Color(0xFF6B7280),
                                      fontSize: 10,
                                    ),
                                  ),
                                )
                              : ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: player.cards.length,
                                  separatorBuilder: (_, int index) =>
                                      const SizedBox(width: 3),
                                  itemBuilder:
                                      (BuildContext context, int index) {
                                        return _playingCard(
                                          rank: player.cards[index],
                                          width: 16,
                                          height: 24,
                                        );
                                      },
                                ),
                        ),
                        const SizedBox(height: 4),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          decoration: BoxDecoration(
                            color: recommendationColor.withValues(alpha: 0.88),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            recommendationLabel,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 14,
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    );
                  }

                  final bool ultraDense = constraints.maxHeight < 170;
                  final bool dense = ultraDense || constraints.maxHeight < 230;
                  final double totalSize = ultraDense
                      ? 22
                      : dense
                      ? (compact ? 24 : 26)
                      : (compact ? 28 : 32);
                  final double cardWidth = ultraDense
                      ? 24
                      : dense
                      ? (compact ? 28 : 32)
                      : (compact ? 34 : 40);
                  final double cardHeight = ultraDense
                      ? 36
                      : dense
                      ? (compact ? 42 : 46)
                      : (compact ? 50 : 58);

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '${player.name.toUpperCase()} - TOTAL',
                                  style: TextStyle(
                                    fontSize: dense ? 9 : 10,
                                    color: Color(0xFF9CA3AF),
                                    letterSpacing: 1.1,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    totalText,
                                    style: TextStyle(
                                      fontSize: totalSize,
                                      height: 1.0,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (isMain)
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: <Widget>[
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      _money(player.currentBet),
                                      style: TextStyle(
                                        fontSize: ultraDense
                                            ? 13
                                            : dense
                                            ? 14
                                            : 17,
                                        color: const Color(0xFFFBBF24),
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    _circleControl(
                                      size: ultraDense ? 18 : 21,
                                      iconSize: ultraDense ? 11 : 13,
                                      icon: Icons.remove,
                                      onTap: () => _adjustBet(player.id, -1),
                                    ),
                                    const SizedBox(width: 4),
                                    _circleControl(
                                      size: ultraDense ? 18 : 21,
                                      iconSize: ultraDense ? 11 : 13,
                                      icon: Icons.add,
                                      onTap: () => _adjustBet(player.id, 1),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const Text(
                                      'Joueur App',
                                      style: TextStyle(
                                        fontSize: 9,
                                        color: Color(0xFF9CA3AF),
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    if (!ultraDense) ...<Widget>[
                                      const SizedBox(width: 4),
                                      GestureDetector(
                                        onTap: () => _toggleAutoBet(player.id),
                                        child: AnimatedContainer(
                                          duration: const Duration(
                                            milliseconds: 160,
                                          ),
                                          width: ultraDense ? 20 : 24,
                                          height: ultraDense ? 14 : 16,
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            color: player.useAutoBet
                                                ? const Color(
                                                    0xFF10B981,
                                                  ).withValues(alpha: 0.26)
                                                : Colors.white.withValues(
                                                    alpha: 0.12,
                                                  ),
                                            border: Border.all(
                                              color: player.useAutoBet
                                                  ? const Color(
                                                      0xFF10B981,
                                                    ).withValues(alpha: 0.55)
                                                  : Colors.white.withValues(
                                                      alpha: 0.25,
                                                    ),
                                            ),
                                          ),
                                          child: Align(
                                            alignment: player.useAutoBet
                                                ? Alignment.centerRight
                                                : Alignment.centerLeft,
                                            child: Container(
                                              margin:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 2,
                                                  ),
                                              width: ultraDense ? 8 : 9,
                                              height: ultraDense ? 8 : 9,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: player.useAutoBet
                                                    ? const Color(0xFF10B981)
                                                    : const Color(0xFF94A3B8),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            )
                          else if (isMainOwned)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: const Color(
                                  0xFFA855F7,
                                ).withValues(alpha: 0.15),
                                border: Border.all(
                                  color: const Color(
                                    0xFFA855F7,
                                  ).withValues(alpha: 0.42),
                                ),
                              ),
                              child: const Text(
                                'MAIN SPLIT',
                                style: TextStyle(
                                  fontSize: 9,
                                  color: Color(0xFFD8B4FE),
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.7,
                                ),
                              ),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: Colors.white.withValues(alpha: 0.06),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                              ),
                              child: const Text(
                                'JOUEUR TABLE',
                                style: TextStyle(
                                  fontSize: 9,
                                  color: Color(0xFF94A3B8),
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.7,
                                ),
                              ),
                            ),
                        ],
                      ),
                      SizedBox(height: dense ? 4 : 8),
                      SizedBox(
                        height: cardHeight,
                        child: player.cards.isEmpty
                            ? const Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'Aucune carte joueur',
                                  style: TextStyle(
                                    color: Color(0xFF6B7280),
                                    fontSize: 12,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: player.cards.length,
                                separatorBuilder: (_, int index) => SizedBox(
                                  width: dense ? 4 : (compact ? 6 : 8),
                                ),
                                itemBuilder: (BuildContext context, int index) {
                                  return _playingCard(
                                    rank: player.cards[index],
                                    width: cardWidth,
                                    height: cardHeight,
                                  );
                                },
                              ),
                      ),
                      SizedBox(height: dense ? 4 : 8),
                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.symmetric(
                          vertical: ultraDense
                              ? 4
                              : dense
                              ? 6
                              : (compact ? 8 : 10),
                        ),
                        decoration: BoxDecoration(
                          color: recommendationColor.withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: <BoxShadow>[
                            BoxShadow(
                              color: recommendationColor.withValues(
                                alpha: 0.28,
                              ),
                              blurRadius: 14,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Column(
                          children: <Widget>[
                            if (!ultraDense)
                              const Text(
                                'RECOMMANDATION',
                                style: TextStyle(
                                  fontSize: 9,
                                  color: Colors.white70,
                                  letterSpacing: 1.3,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            if (!ultraDense) const SizedBox(height: 2),
                            Text(
                              recommendationLabel,
                              style: TextStyle(
                                fontSize: ultraDense
                                    ? 17
                                    : dense
                                    ? (compact ? 18 : 20)
                                    : (compact ? 22 : 26),
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!dense &&
                          recommendation?.countDeviationAction != null &&
                          recommendation?.countDeviationAction !=
                              recommendation?.action) ...<Widget>[
                        const SizedBox(height: 6),
                        Text(
                          'Déviation TC: ${recommendation!.countDeviationAction!.shortLabel} '
                          '(${recommendation.countDeviationReason})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFFFDE68A),
                          ),
                        ),
                      ],
                      if (!ultraDense) ...<Widget>[
                        SizedBox(height: dense ? 4 : 6),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                isMainOwned
                                    ? 'BR: ${_money(bankrollOwner.bankroll)} • ${player.lastDecision}'
                                    : 'Joueur externe • ${player.lastDecision}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: dense ? 11 : (compact ? 12 : 13),
                                  color: const Color(0xFFD1D5DB),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (_players.length > 1 &&
                                !dense &&
                                !isMain &&
                                !player.isSplitHand)
                              IconButton(
                                onPressed: () => _removePlayer(player.id),
                                icon: const Icon(
                                  Icons.close,
                                  size: 18,
                                  color: Color(0xFFF87171),
                                ),
                                tooltip: 'Retirer ce joueur',
                              ),
                          ],
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ),
        child: const SizedBox.shrink(),
      ),
    );
  }

  Widget _circleControl({
    required IconData icon,
    required VoidCallback onTap,
    double size = 24,
    double iconSize = 14,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: 0.08),
          border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
        ),
        child: Icon(icon, size: iconSize),
      ),
    );
  }

  Widget _buildGlobalControls({required bool compact}) {
    final bool canUndo =
        _dealHistory.isNotEmpty &&
        _dealHistory.first.phase != RoundPhase.roundComplete;

    String centerLabel = 'Distrib. Auto';
    VoidCallback? centerAction;
    Color centerBg = const Color(0xFF10B981).withValues(alpha: 0.12);
    Color centerBorder = const Color(0xFF10B981).withValues(alpha: 0.35);
    Color centerText = const Color(0xFF10B981);

    switch (_roundPhase) {
      case RoundPhase.initialDeal:
        centerLabel = 'Distribution';
        centerAction = null;
        break;
      case RoundPhase.playerTurns:
        centerLabel = 'Joueur Suivant';
        centerAction = _skipCurrentPlayer;
        break;
      case RoundPhase.dealerTurn:
        centerLabel = _canSettleRound ? 'Auto règlement' : 'Tour Croupier';
        centerAction = _canSettleRound ? _settleRoundAutomatically : null;
        break;
      case RoundPhase.roundComplete:
        centerLabel = 'Main Suivante';
        centerAction = _nextHand;
        break;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _controlButton(
              compact: compact,
              label: 'Annuler',
              onTap: canUndo ? _undoLastCard : null,
              background: Colors.white.withValues(alpha: 0.06),
              border: Colors.white.withValues(alpha: 0.16),
              textColor: const Color(0xFFF3F4F6),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _controlButton(
              compact: compact,
              label: centerLabel,
              onTap: centerAction,
              background: centerBg,
              border: centerBorder,
              textColor: centerText,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _controlButton(
              compact: compact,
              label: 'Nouveau Sabot',
              onTap: _newShoe,
              background: const Color(0xFF7F1D1D).withValues(alpha: 0.22),
              border: const Color(0xFFEF4444).withValues(alpha: 0.4),
              textColor: const Color(0xFFF87171),
            ),
          ),
        ],
      ),
    );
  }

  Widget _controlButton({
    required bool compact,
    required String label,
    required VoidCallback? onTap,
    required Color background,
    required Color border,
    required Color textColor,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: EdgeInsets.symmetric(vertical: compact ? 8 : 10),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: border),
        ),
        child: Text(
          label.toUpperCase(),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: compact ? 9 : 10,
            letterSpacing: 0.8,
            color: textColor,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Widget _buildBottomInteractionPanel({required bool compact}) {
    final TablePlayer? currentPlayer = _currentTurnPlayer;
    final TablePlayer? currentOwner = currentPlayer == null
        ? null
        : _bankrollOwnerFor(currentPlayer);
    final bool waitingCard = _awaitingHitCard || _awaitingDoubleCard;
    final bool canAct =
        _roundPhase == RoundPhase.playerTurns &&
        currentPlayer != null &&
        !waitingCard;
    final bool canDouble =
        currentPlayer != null &&
        currentOwner != null &&
        canAct &&
        currentPlayer.cards.length == 2 &&
        currentOwner.bankroll >=
            _normalizeBet(currentPlayer.currentBet, currentOwner.bankroll);
    final bool canSplit =
        currentPlayer != null &&
        currentOwner != null &&
        canAct &&
        currentPlayer.cards.length == 2 &&
        BlackjackHand(cards: currentPlayer.cards).canSplit &&
        currentOwner.bankroll >=
            _normalizeBet(currentPlayer.currentBet, currentOwner.bankroll);

    return ClipRRect(
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(34),
        topRight: Radius.circular(34),
      ),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          padding: EdgeInsets.fromLTRB(
            14,
            compact ? 8 : 12,
            14,
            compact ? 8 : 12,
          ),
          decoration: BoxDecoration(
            color: const Color(0xFF0F172A).withValues(alpha: 0.58),
            border: Border(
              top: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
            ),
          ),
          child: Column(
            children: <Widget>[
              Container(
                width: double.infinity,
                padding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: compact ? 5 : 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: Colors.white.withValues(alpha: 0.05),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.10),
                  ),
                ),
                child: compact
                    ? Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              _phaseLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF10B981),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _currentReceiverLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Column(
                        children: <Widget>[
                          Text(
                            _phaseLabel.toUpperCase(),
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF10B981),
                              letterSpacing: 1.1,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Prochaine carte: $_currentReceiverLabel',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (waitingCard)
                            const Text(
                              'Attente carte joueur...',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFF9CA3AF),
                              ),
                            ),
                        ],
                      ),
              ),
              SizedBox(height: compact ? 4 : 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _playerActionButton(
                      compact: compact,
                      label: 'Hit',
                      color: const Color(0xFF10B981),
                      onTap: canAct
                          ? () => _onPlayerAction(PlayerAction.hit)
                          : null,
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 8),
                  Expanded(
                    child: _playerActionButton(
                      compact: compact,
                      label: 'Stand',
                      color: const Color(0xFFF59E0B),
                      onTap: canAct
                          ? () => _onPlayerAction(PlayerAction.stand)
                          : null,
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 8),
                  Expanded(
                    child: _playerActionButton(
                      compact: compact,
                      label: 'Double',
                      color: const Color(0xFF0EA5E9),
                      onTap: canDouble
                          ? () => _onPlayerAction(PlayerAction.doubleDown)
                          : null,
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 8),
                  Expanded(
                    child: _playerActionButton(
                      compact: compact,
                      label: 'Split',
                      color: const Color(0xFFA855F7),
                      onTap: canSplit
                          ? () => _onPlayerAction(PlayerAction.split)
                          : null,
                    ),
                  ),
                ],
              ),
              if (!compact)
                Container(
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.only(left: 2),
                  child: const Text(
                    'Cartes tirées',
                    style: TextStyle(
                      fontSize: 11,
                      color: Color(0xFF9CA3AF),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              SizedBox(height: compact ? 2 : 8),
              Expanded(child: _buildCardInputGrid(compact: compact)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _playerActionButton({
    required bool compact,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: EdgeInsets.symmetric(vertical: compact ? 6 : 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: color.withValues(alpha: 0.22),
          border: Border.all(color: color.withValues(alpha: 0.48)),
        ),
        child: Text(
          label.toUpperCase(),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: onTap == null ? const Color(0xFF6B7280) : color,
            fontSize: compact ? 9 : 12,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.6,
          ),
        ),
      ),
    );
  }

  Widget _buildCardInputGrid({required bool compact}) {
    final bool canInput =
        _roundPhase == RoundPhase.initialDeal ||
        _roundPhase == RoundPhase.dealerTurn ||
        (_roundPhase == RoundPhase.playerTurns &&
            (_awaitingHitCard || _awaitingDoubleCard));
    final bool canUndo =
        _dealHistory.isNotEmpty &&
        _dealHistory.first.phase != RoundPhase.roundComplete;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double spacing = compact ? 4 : 8;
        final double rawButtonHeight =
            (constraints.maxHeight - (spacing * 2)) / 3;
        final double buttonHeight = rawButtonHeight.clamp(24.0, 58.0);

        return Column(
          children: <Widget>[
            _keypadRow(
              <CardRank>[
                CardRank.ace,
                CardRank.two,
                CardRank.three,
                CardRank.four,
                CardRank.five,
              ],
              enabled: canInput,
              buttonHeight: buttonHeight,
            ),
            SizedBox(height: spacing),
            _keypadRow(
              <CardRank>[
                CardRank.six,
                CardRank.seven,
                CardRank.eight,
                CardRank.nine,
                CardRank.ten,
              ],
              enabled: canInput,
              buttonHeight: buttonHeight,
            ),
            SizedBox(height: spacing),
            Row(
              children: <Widget>[
                Expanded(
                  child: _keypadCardButton(
                    CardRank.jack,
                    enabled: canInput,
                    buttonHeight: buttonHeight,
                  ),
                ),
                SizedBox(width: spacing),
                Expanded(
                  child: _keypadCardButton(
                    CardRank.queen,
                    enabled: canInput,
                    buttonHeight: buttonHeight,
                  ),
                ),
                SizedBox(width: spacing),
                Expanded(
                  child: _keypadCardButton(
                    CardRank.king,
                    enabled: canInput,
                    buttonHeight: buttonHeight,
                  ),
                ),
                SizedBox(width: spacing),
                Expanded(
                  flex: 2,
                  child: InkWell(
                    onTap: canUndo ? _undoLastCard : null,
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      height: buttonHeight,
                      decoration: BoxDecoration(
                        color: canUndo
                            ? const Color(0xFF7F1D1D).withValues(alpha: 0.4)
                            : const Color(0xFF334155).withValues(alpha: 0.25),
                        border: Border.all(
                          color: canUndo
                              ? const Color(0xFFEF4444).withValues(alpha: 0.35)
                              : const Color(0xFF64748B).withValues(alpha: 0.35),
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.backspace_outlined,
                          color: Color(0xFFFCA5A5),
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _keypadRow(
    List<CardRank> ranks, {
    required bool enabled,
    required double buttonHeight,
  }) {
    return Row(
      children: ranks
          .map(
            (CardRank rank) => Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: rank == ranks.last ? 0 : 8),
                child: _keypadCardButton(
                  rank,
                  enabled: enabled,
                  buttonHeight: buttonHeight,
                ),
              ),
            ),
          )
          .toList(),
    );
  }

  Widget _keypadCardButton(
    CardRank rank, {
    required bool enabled,
    required double buttonHeight,
  }) {
    return InkWell(
      onTap: enabled ? () => _dealCard(rank) : null,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: buttonHeight,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: enabled
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.white.withValues(alpha: 0.02),
          border: Border.all(color: Colors.white.withValues(alpha: 0.13)),
        ),
        child: Center(
          child: Text(
            rank.label,
            style: TextStyle(
              fontSize: buttonHeight < 32
                  ? 14
                  : buttonHeight < 48
                  ? 18
                  : 22,
              fontWeight: FontWeight.w800,
              color: enabled ? Colors.white : const Color(0xFF6B7280),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatsScreen() {
    final double winRate = _totalHandsPlayed == 0
        ? 0
        : (_totalWins / _totalHandsPlayed * 100).clamp(0.0, 100.0);
    final double highestBet = _mainPlayer?.currentBet ?? 0;

    final List<double> trend = _buildBankrollTrend();
    final DeckComposition composition = _deckComposition();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _statsHeadlineCard(trend),
          const SizedBox(height: 14),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 2,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 1.45,
            children: <Widget>[
              _statsMetricCard(
                title: 'Total Hands',
                value: _totalHandsPlayed.toString(),
                subtitle:
                    '${_bankrollHistory.take(20).length} dernières mains suivies',
                accent: const Color(0xFF10B981),
              ),
              _statsMetricCard(
                title: 'Win Rate',
                value: '${winRate.toStringAsFixed(1)}%',
                subtitle: winRate >= 50 ? 'Au-dessus de 50%' : 'Sous 50%',
                accent: const Color(0xFFFBBF24),
              ),
              _statsMetricCard(
                title: 'Profit/Loss',
                value: _signedMoney(_sessionProfit),
                subtitle: 'ROI ${_signed(_sessionRoi, 1)}%',
                accent: _sessionProfit >= 0
                    ? const Color(0xFF10B981)
                    : const Color(0xFFEF4444),
              ),
              _statsMetricCard(
                title: 'Highest Bet',
                value: _money(highestBet),
                subtitle: 'Selon la mise courante des joueurs',
                accent: const Color(0xFFFBBF24),
              ),
            ],
          ),
          const SizedBox(height: 14),
          GlassPanel(
            borderRadius: 16,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Row(
                  children: <Widget>[
                    Icon(Icons.style_outlined, color: Color(0xFF10B981)),
                    SizedBox(width: 8),
                    Text(
                      'Deck Composition',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'True Count: ${_signed(_trueCount, 1)} • '
                  '${_formatDeckCount(_totalDecks)} decks',
                  style: const TextStyle(
                    color: Color(0xFF9FB2A8),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 12),
                _compositionBar(
                  title: 'High Cards (10-A)',
                  percentage: composition.highPercent,
                  color: const Color(0xFF10B981),
                ),
                const SizedBox(height: 10),
                _compositionBar(
                  title: 'Low Cards (2-6)',
                  percentage: composition.lowPercent,
                  color: const Color(0xFF94A3B8),
                ),
                const SizedBox(height: 10),
                _compositionBar(
                  title: 'Neutral (7-9)',
                  percentage: composition.neutralPercent,
                  color: const Color(0xFF64748B),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          GlassPanel(
            borderRadius: 16,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Expanded(
                      child: Text(
                        'Basic Strategy Chart',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    _smallTag('Hard', active: true),
                    const SizedBox(width: 6),
                    _smallTag('Soft'),
                    const SizedBox(width: 6),
                    _smallTag('Pairs'),
                  ],
                ),
                const SizedBox(height: 10),
                _buildMiniStrategyTable(),
              ],
            ),
          ),
          const SizedBox(height: 14),
          GlassPanel(
            borderRadius: 16,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Historique Bankroll',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                if (_bankrollHistory.isEmpty)
                  const Text(
                    'Aucun résultat enregistré.',
                    style: TextStyle(color: Color(0xFF9CA3AF)),
                  )
                else
                  Column(
                    children: _bankrollHistory.take(8).map((
                      BankrollEvent event,
                    ) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: <Widget>[
                            SizedBox(
                              width: 82,
                              child: Text(
                                event.playerName,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '${event.outcome.label} • ${_money(event.bet)}',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            Text(
                              _signedMoney(event.delta),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: event.delta >= 0
                                    ? const Color(0xFF86EFAC)
                                    : const Color(0xFFFCA5A5),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statsHeadlineCard(List<double> trend) {
    final String trendLabel = _sessionProfit >= 0
        ? '+${_sessionRoi.toStringAsFixed(1)}%'
        : '${_sessionRoi.toStringAsFixed(1)}%';
    return GlassPanel(
      borderRadius: 18,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'Current Bankroll',
                      style: TextStyle(fontSize: 13, color: Color(0xFF9CA3AF)),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _money(_sessionBankroll),
                      style: const TextStyle(
                        fontSize: 34,
                        fontWeight: FontWeight.w900,
                        height: 1.0,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        _sessionProfit >= 0
                            ? Icons.trending_up
                            : Icons.trending_down,
                        size: 16,
                        color: _sessionProfit >= 0
                            ? const Color(0xFF10B981)
                            : const Color(0xFFEF4444),
                      ),
                      const SizedBox(width: 2),
                      Text(
                        trendLabel,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: _sessionProfit >= 0
                              ? const Color(0xFF10B981)
                              : const Color(0xFFEF4444),
                        ),
                      ),
                    ],
                  ),
                  const Text(
                    'Session active',
                    style: TextStyle(fontSize: 11, color: Color(0xFF6B7280)),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            height: 160,
            width: double.infinity,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: const Color(0xFF10B981).withValues(alpha: 0.08),
              border: Border.all(
                color: const Color(0xFF10B981).withValues(alpha: 0.22),
              ),
            ),
            child: CustomPaint(
              painter: BankrollChartPainter(
                values: trend,
                lineColor: const Color(0xFF10B981),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statsMetricCard({
    required String title,
    required String value,
    required String subtitle,
    required Color accent,
  }) {
    return GlassPanel(
      borderRadius: 14,
      padding: const EdgeInsets.all(12),
      borderColor: accent.withValues(alpha: 0.45),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title.toUpperCase(),
            style: const TextStyle(
              fontSize: 10,
              color: Color(0xFF9CA3AF),
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w900,
              height: 1.0,
            ),
          ),
          const Spacer(),
          Text(subtitle, style: TextStyle(fontSize: 11, color: accent)),
        ],
      ),
    );
  }

  DeckComposition _deckComposition() {
    final int totalHigh = (_totalDecks * 20).round();
    final int totalLow = (_totalDecks * 20).round();
    final int totalNeutral = (_totalDecks * 12).round();

    int seenHigh = 0;
    int seenLow = 0;
    int seenNeutral = 0;

    for (final MapEntry<CardRank, int> entry in _seenByRank.entries) {
      if (entry.key.isHigh) {
        seenHigh += entry.value;
      } else if (entry.key.isLow) {
        seenLow += entry.value;
      } else {
        seenNeutral += entry.value;
      }
    }

    final int remainingHigh = math.max(0, totalHigh - seenHigh);
    final int remainingLow = math.max(0, totalLow - seenLow);
    final int remainingNeutral = math.max(0, totalNeutral - seenNeutral);

    final int remainingTotal = math.max(
      1,
      remainingHigh + remainingLow + remainingNeutral,
    );

    return DeckComposition(
      highPercent: remainingHigh / remainingTotal,
      lowPercent: remainingLow / remainingTotal,
      neutralPercent: remainingNeutral / remainingTotal,
    );
  }

  Widget _compositionBar({
    required String title,
    required double percentage,
    required Color color,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontSize: 12, color: Color(0xFFE5E7EB)),
              ),
            ),
            Text(
              '${(percentage * 100).toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 12,
                color: color,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            minHeight: 8,
            value: percentage,
            backgroundColor: Colors.white.withValues(alpha: 0.08),
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _smallTag(String label, {bool active = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: active
            ? const Color(0xFF10B981).withValues(alpha: 0.28)
            : Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          fontSize: 10,
          color: active ? const Color(0xFF10B981) : const Color(0xFF94A3B8),
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildMiniStrategyTable() {
    TableRow row(
      String you,
      String c2,
      String c3,
      String c4,
      String c5,
      String c6,
      String c7p,
    ) {
      return TableRow(
        children: <Widget>[
          _tableCell(you, isHeader: true),
          _tableCell(c2),
          _tableCell(c3),
          _tableCell(c4),
          _tableCell(c5),
          _tableCell(c6),
          _tableCell(c7p),
        ],
      );
    }

    return Table(
      border: TableBorder.all(color: Colors.white.withValues(alpha: 0.08)),
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: <TableRow>[
        TableRow(
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
          ),
          children: <Widget>[
            _tableCell('YOU', isHeader: true),
            _tableCell('2', isDealer: true),
            _tableCell('3', isDealer: true),
            _tableCell('4', isDealer: true),
            _tableCell('5', isDealer: true),
            _tableCell('6', isDealer: true),
            _tableCell('7+', isDealer: true),
          ],
        ),
        row('11', 'D', 'D', 'D', 'D', 'D', 'D'),
        row('12', 'H', 'H', 'S', 'S', 'S', 'H'),
        row('13-16', 'S', 'S', 'S', 'S', 'S', 'H'),
        row('17+', 'S', 'S', 'S', 'S', 'S', 'S'),
      ],
    );
  }

  Widget _tableCell(
    String text, {
    bool isHeader = false,
    bool isDealer = false,
  }) {
    final bool isDouble = text == 'D';
    final bool isStand = text == 'S';
    final bool isHit = text == 'H';

    Color background = Colors.transparent;
    Color foreground = const Color(0xFFE5E7EB);
    if (isDouble) {
      background = const Color(0xFF10B981).withValues(alpha: 0.18);
      foreground = const Color(0xFF34D399);
    } else if (isStand) {
      background = const Color(0xFFFBBF24).withValues(alpha: 0.17);
      foreground = const Color(0xFFFDE68A);
    } else if (isHit) {
      background = const Color(0xFF334155).withValues(alpha: 0.36);
      foreground = const Color(0xFFCBD5E1);
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      color: background,
      alignment: Alignment.center,
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: isHeader || isDealer ? FontWeight.w800 : FontWeight.w700,
          color: isHeader
              ? const Color(0xFFF1F5F9)
              : isDealer
              ? const Color(0xFFFBBF24)
              : foreground,
        ),
      ),
    );
  }

  List<double> _buildBankrollTrend() {
    if (_bankrollHistory.isEmpty) {
      return <double>[_sessionStartingBankroll, _sessionBankroll];
    }
    final List<BankrollEvent> slice = _bankrollHistory
        .take(24)
        .toList()
        .reversed
        .toList();
    double running = _sessionStartingBankroll;
    final List<double> values = <double>[running];
    for (final BankrollEvent event in slice) {
      running += event.delta;
      values.add(running);
    }
    return values;
  }

  Widget _buildGuideScreen() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 20),
      child: Column(
        children: <Widget>[
          GlassPanel(
            borderRadius: 16,
            padding: const EdgeInsets.all(14),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Guide rapide',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                ),
                SizedBox(height: 10),
                Text(
                  '1. Sélectionnez une cible (croupier ou joueur).\n'
                  '2. Touchez chaque carte tirée dans le pavé du bas.\n'
                  '3. L’action optimale apparaît sur la carte du joueur.\n'
                  '4. Validez le résultat (Win/Lose/Push/BJ) pour gérer la bankroll.\n'
                  '5. Main suivante: garde le count. Nouveau sabot: reset le count.',
                  style: TextStyle(height: 1.45),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          GlassPanel(
            borderRadius: 16,
            padding: const EdgeInsets.all(14),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Rappels',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
                SizedBox(height: 10),
                Text(
                  'Hi-Lo: 2-6 = +1, 7-9 = 0, 10-A = -1.\n'
                  'True Count = Running Count / Decks restants.\n'
                  'La recommandation utilise stratégie de base multi-decks + déviations TC.',
                  style: TextStyle(height: 1.45),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileScreen() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 20),
      child: Column(
        children: <Widget>[
          GlassPanel(
            borderRadius: 16,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Profil Session',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 10),
                _profileRow(
                  'Bankroll départ total',
                  _money(_sessionStartingBankroll),
                ),
                _profileRow('Bankroll actuelle', _money(_sessionBankroll)),
                _profileRow('Profit / Loss', _signedMoney(_sessionProfit)),
                _profileRow('ROI', '${_signed(_sessionRoi, 1)}%'),
                _profileRow('Hands jouées', _totalHandsPlayed.toString()),
                _profileRow('Decks', _formatDeckCount(_totalDecks)),
                _profileRow('Profil mise conseillé', _betSizingMode.label),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _openSessionSetup,
                  icon: const Icon(Icons.tune_rounded),
                  label: const Text('Configurer / relancer session'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          GlassPanel(
            borderRadius: 16,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: _players
                  .where((TablePlayer player) => !player.isSplitHand)
                  .map(
                    (TablePlayer player) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              player.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            _money(player.bankroll),
                            style: const TextStyle(
                              color: Color(0xFFFBBF24),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _profileRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Color(0xFF9CA3AF)),
            ),
          ),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _buildBottomNavigation() {
    return SizedBox(
      height: 80,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.topCenter,
        children: <Widget>[
          Positioned.fill(
            top: 10,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF0B1110).withValues(alpha: 0.88),
                border: Border(
                  top: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: _navItem(
                          icon: Icons.casino_outlined,
                          label: 'Play',
                          selected: _tabIndex == 0,
                          onTap: () => setState(() => _tabIndex = 0),
                        ),
                      ),
                      Expanded(
                        child: _navItem(
                          icon: Icons.analytics_outlined,
                          label: 'Stats',
                          selected: _tabIndex == 1,
                          onTap: () => setState(() => _tabIndex = 1),
                        ),
                      ),
                      const SizedBox(width: 52),
                      Expanded(
                        child: _navItem(
                          icon: Icons.menu_book_outlined,
                          label: 'Guide',
                          selected: _tabIndex == 2,
                          onTap: () => setState(() => _tabIndex = 2),
                        ),
                      ),
                      Expanded(
                        child: _navItem(
                          icon: Icons.person_outline_rounded,
                          label: 'Profile',
                          selected: _tabIndex == 3,
                          onTap: () => setState(() => _tabIndex = 3),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: -1,
            child: GestureDetector(
              onTap: _openSessionSetup,
              child: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF10B981),
                  border: Border.all(color: const Color(0xFF032A20), width: 3),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: const Color(0xFF10B981).withValues(alpha: 0.45),
                      blurRadius: 12,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: const Icon(Icons.add, color: Colors.white, size: 24),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _navItem({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final Color color = selected
        ? const Color(0xFF10B981)
        : const Color(0xFF6B7280);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, color: color, size: 20),
            const SizedBox(height: 1),
            Text(
              label.toUpperCase(),
              style: TextStyle(
                color: color,
                fontSize: 9,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playingCard({
    required CardRank rank,
    required double width,
    required double height,
  }) {
    final bool red = rank.isRedSuit;
    final Color color = red ? const Color(0xFFDC2626) : const Color(0xFF111827);

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        gradient: const LinearGradient(
          colors: <Color>[Color(0xFFF8FAFC), Color(0xFFE2E8F0)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: const Color(0xFFCBD5E1)),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 10,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              rank.label,
              style: TextStyle(
                fontSize: width > 50 ? 16 : 11,
                fontWeight: FontWeight.w900,
                color: color,
                height: 1.0,
              ),
            ),
            const Spacer(),
            Align(
              alignment: Alignment.bottomRight,
              child: Text(
                rank.suitSymbol,
                style: TextStyle(
                  color: color,
                  fontSize: width > 50 ? 23 : 14,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Color _actionColor(StrategyAction? action) {
    if (action == null) {
      return const Color(0xFF334155);
    }
    return switch (action) {
      StrategyAction.hit => const Color(0xFFF97316),
      StrategyAction.stand => const Color(0xFF16A34A),
      StrategyAction.doubleDown => const Color(0xFF0EA5E9),
      StrategyAction.split => const Color(0xFFA855F7),
    };
  }

  static Widget _sliderLabel(String label, String value) {
    return Row(
      children: <Widget>[
        Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
        Text(
          value,
          style: const TextStyle(
            color: Color(0xFFFDE68A),
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }

  static String _money(double value) {
    return '${value.toStringAsFixed(0)}€';
  }

  static String _signedMoney(double value) {
    final String abs = '${value.abs().toStringAsFixed(0)}€';
    return value >= 0 ? '+$abs' : '-$abs';
  }

  static String _signed(double value, int decimals) {
    final String formatted = value.toStringAsFixed(decimals);
    return value >= 0 ? '+$formatted' : formatted;
  }

  static String _formatDeckCount(double value) {
    if ((value - value.round()).abs() < 0.001) {
      return value.toStringAsFixed(0);
    }
    return value.toStringAsFixed(1);
  }

  static double _roundToHalf(double value) {
    return (value * 2).roundToDouble() / 2;
  }
}

class _PulseDot extends StatefulWidget {
  const _PulseDot();

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.4, end: 1).animate(_controller),
      child: const DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Color(0xFF10B981),
        ),
        child: SizedBox(width: 7, height: 7),
      ),
    );
  }
}

class CasinoBackground extends StatelessWidget {
  const CasinoBackground({super.key});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        Container(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment.topCenter,
              radius: 1.4,
              colors: <Color>[
                Color(0xFF142D22),
                Color(0xFF0A0F0D),
                Color(0xFF060402),
              ],
            ),
          ),
        ),
        Positioned(
          top: -140,
          right: -110,
          child: _glow(const Color(0xFF10B981).withValues(alpha: 0.20), 280),
        ),
        Positioned(
          bottom: -120,
          left: -100,
          child: _glow(const Color(0xFFFBBF24).withValues(alpha: 0.16), 260),
        ),
      ],
    );
  }

  Widget _glow(Color color, double size) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );
  }
}

class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius = 16,
    this.borderColor,
    this.foreground,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final Color? borderColor;
  final Widget? foreground;

  @override
  Widget build(BuildContext context) {
    final Widget content = foreground ?? child;
    return Container(
      margin: margin,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(borderRadius),
              border: Border.all(
                color: borderColor ?? Colors.white.withValues(alpha: 0.10),
              ),
            ),
            child: content,
          ),
        ),
      ),
    );
  }
}

class SessionConfig {
  SessionConfig({
    required this.startingBankroll,
    required this.tableMinimum,
    required this.totalDecks,
    required this.playerCount,
    required this.shoeMode,
    required this.betSizingMode,
  });

  final double startingBankroll;
  final double tableMinimum;
  final double totalDecks;
  final int playerCount;
  final ShoeEstimationMode shoeMode;
  final BetSizingMode betSizingMode;
}

class TablePlayer {
  TablePlayer({
    required this.id,
    required this.name,
    required this.startingBankroll,
    required this.bankroll,
    required this.currentBet,
    required this.useAutoBet,
    this.turnCompleted = false,
    this.splitFromPlayerId,
  });

  final int id;
  final String name;
  final int? splitFromPlayerId;
  final double startingBankroll;
  double bankroll;
  double currentBet;
  bool useAutoBet;
  bool turnCompleted;
  bool surrendered = false;
  bool doubled = false;
  bool naturalBlackjack = false;
  String lastDecision = '—';
  final List<CardRank> cards = <CardRank>[];
  int wins = 0;
  int losses = 0;
  int pushes = 0;
  int blackjacks = 0;

  bool get isSplitHand => splitFromPlayerId != null;

  int get bankrollOwnerId => splitFromPlayerId ?? id;

  int get handsPlayed => wins + losses + pushes + blackjacks;
}

class DealEvent {
  DealEvent({
    required this.rank,
    required this.toDealer,
    required this.playerId,
    required this.phase,
    required this.phaseBefore,
    required this.initialDealCardsBefore,
    required this.currentTurnIndexBefore,
    required this.dealerHoleRevealedBefore,
    required this.awaitingHitBefore,
    required this.awaitingDoubleBefore,
    required this.selectedPlayerIdBefore,
    this.playerTurnCompletedBefore,
    this.playerSurrenderedBefore,
    this.playerDoubledBefore,
    this.playerNaturalBefore,
    this.playerLastDecisionBefore,
    required this.timestamp,
  });

  final CardRank rank;
  final bool toDealer;
  final int? playerId;
  final RoundPhase phase;
  final RoundPhase phaseBefore;
  final int initialDealCardsBefore;
  final int currentTurnIndexBefore;
  final bool dealerHoleRevealedBefore;
  final bool awaitingHitBefore;
  final bool awaitingDoubleBefore;
  final int selectedPlayerIdBefore;
  final bool? playerTurnCompletedBefore;
  final bool? playerSurrenderedBefore;
  final bool? playerDoubledBefore;
  final bool? playerNaturalBefore;
  final String? playerLastDecisionBefore;
  final DateTime timestamp;
}

class BankrollEvent {
  BankrollEvent({
    required this.playerId,
    required this.playerName,
    required this.outcome,
    required this.bet,
    required this.delta,
    required this.timestamp,
  });

  final int playerId;
  final String playerName;
  final HandOutcome outcome;
  final double bet;
  final double delta;
  final DateTime timestamp;
}

class DeckComposition {
  DeckComposition({
    required this.highPercent,
    required this.lowPercent,
    required this.neutralPercent,
  });

  final double highPercent;
  final double lowPercent;
  final double neutralPercent;
}

class BankrollChartPainter extends CustomPainter {
  BankrollChartPainter({required this.values, required this.lineColor});

  final List<double> values;
  final Color lineColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) {
      return;
    }

    final double minV = values.reduce(math.min);
    final double maxV = values.reduce(math.max);
    final double range = math.max(1, maxV - minV);

    final Path linePath = Path();
    final Path fillPath = Path();

    for (int i = 0; i < values.length; i++) {
      final double x = size.width * (i / (values.length - 1));
      final double norm = (values[i] - minV) / range;
      final double y = size.height - (norm * (size.height - 16)) - 8;
      if (i == 0) {
        linePath.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        linePath.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }

    fillPath.lineTo(size.width, size.height);
    fillPath.close();

    final Paint fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          lineColor.withValues(alpha: 0.30),
          lineColor.withValues(alpha: 0.02),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));

    final Paint strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = lineColor;

    canvas.drawPath(fillPath, fillPaint);
    canvas.drawPath(linePath, strokePaint);
  }

  @override
  bool shouldRepaint(covariant BankrollChartPainter oldDelegate) {
    return oldDelegate.values != values || oldDelegate.lineColor != lineColor;
  }
}

enum ShoeEstimationMode { precise, approximate }

enum BetSizingMode { secure, balanced, aggressive }

extension BetSizingModeX on BetSizingMode {
  String get label {
    return switch (this) {
      BetSizingMode.secure => 'Sécurisé',
      BetSizingMode.balanced => 'Équilibré',
      BetSizingMode.aggressive => 'Agressif',
    };
  }

  double get unitPercent {
    return switch (this) {
      BetSizingMode.secure => 0.01,
      BetSizingMode.balanced => 0.015,
      BetSizingMode.aggressive => 0.025,
    };
  }

  double get riskCapPercent {
    return switch (this) {
      BetSizingMode.secure => 0.10,
      BetSizingMode.balanced => 0.18,
      BetSizingMode.aggressive => 0.30,
    };
  }

  double multiplierForTrueCount(double trueCount) {
    if (trueCount < 1) {
      return switch (this) {
        BetSizingMode.secure => 1.0,
        BetSizingMode.balanced => 1.2,
        BetSizingMode.aggressive => 1.5,
      };
    }
    if (trueCount < 2) {
      return switch (this) {
        BetSizingMode.secure => 1.5,
        BetSizingMode.balanced => 2.5,
        BetSizingMode.aggressive => 4.0,
      };
    }
    if (trueCount < 3) {
      return switch (this) {
        BetSizingMode.secure => 2.5,
        BetSizingMode.balanced => 5.0,
        BetSizingMode.aggressive => 8.0,
      };
    }
    if (trueCount < 4) {
      return switch (this) {
        BetSizingMode.secure => 4.0,
        BetSizingMode.balanced => 8.0,
        BetSizingMode.aggressive => 12.0,
      };
    }
    if (trueCount < 5) {
      return switch (this) {
        BetSizingMode.secure => 5.5,
        BetSizingMode.balanced => 11.0,
        BetSizingMode.aggressive => 16.0,
      };
    }
    return switch (this) {
      BetSizingMode.secure => 7.0,
      BetSizingMode.balanced => 15.0,
      BetSizingMode.aggressive => 22.0,
    };
  }
}

enum DealTarget { dealer, player }

enum RoundPhase { initialDeal, playerTurns, dealerTurn, roundComplete }

enum PlayerAction { hit, stand, doubleDown, split }

enum HandOutcome { win, lose, push, blackjack }

extension HandOutcomeX on HandOutcome {
  String get label {
    return switch (this) {
      HandOutcome.win => 'Win',
      HandOutcome.lose => 'Lose',
      HandOutcome.push => 'Push',
      HandOutcome.blackjack => 'Blackjack',
    };
  }
}

enum CardRank {
  ace,
  two,
  three,
  four,
  five,
  six,
  seven,
  eight,
  nine,
  ten,
  jack,
  queen,
  king,
}

extension CardRankX on CardRank {
  String get label {
    return switch (this) {
      CardRank.ace => 'A',
      CardRank.two => '2',
      CardRank.three => '3',
      CardRank.four => '4',
      CardRank.five => '5',
      CardRank.six => '6',
      CardRank.seven => '7',
      CardRank.eight => '8',
      CardRank.nine => '9',
      CardRank.ten => '10',
      CardRank.jack => 'J',
      CardRank.queen => 'Q',
      CardRank.king => 'K',
    };
  }

  int get cardValue {
    return switch (this) {
      CardRank.ace => 1,
      CardRank.two => 2,
      CardRank.three => 3,
      CardRank.four => 4,
      CardRank.five => 5,
      CardRank.six => 6,
      CardRank.seven => 7,
      CardRank.eight => 8,
      CardRank.nine => 9,
      CardRank.ten || CardRank.jack || CardRank.queen || CardRank.king => 10,
    };
  }

  int get hiLoValue {
    return switch (this) {
      CardRank.two ||
      CardRank.three ||
      CardRank.four ||
      CardRank.five ||
      CardRank.six => 1,
      CardRank.seven || CardRank.eight || CardRank.nine => 0,
      CardRank.ten ||
      CardRank.jack ||
      CardRank.queen ||
      CardRank.king ||
      CardRank.ace => -1,
    };
  }

  int get dealerValue => this == CardRank.ace ? 11 : cardValue;

  int get pairValue => this == CardRank.ace ? 11 : cardValue;

  bool get isLow {
    return this == CardRank.two ||
        this == CardRank.three ||
        this == CardRank.four ||
        this == CardRank.five ||
        this == CardRank.six;
  }

  bool get isHigh {
    return this == CardRank.ten ||
        this == CardRank.jack ||
        this == CardRank.queen ||
        this == CardRank.king ||
        this == CardRank.ace;
  }

  String get suitSymbol {
    const List<String> suits = <String>['♠', '♥', '♦', '♣'];
    return suits[index % suits.length];
  }

  bool get isRedSuit => suitSymbol == '♥' || suitSymbol == '♦';
}

class BlackjackHand {
  BlackjackHand({required this.cards});

  final List<CardRank> cards;

  int get hardTotal =>
      cards.fold<int>(0, (int sum, CardRank rank) => sum + rank.cardValue);

  int get bestTotal {
    int total = hardTotal;
    int aces = cards.where((CardRank rank) => rank == CardRank.ace).length;
    while (aces > 0 && total + 10 <= 21) {
      total += 10;
      aces -= 1;
    }
    return total;
  }

  bool get isSoft => cards.contains(CardRank.ace) && bestTotal != hardTotal;

  bool get isPair {
    if (cards.length != 2) {
      return false;
    }
    return cards[0].pairValue == cards[1].pairValue;
  }

  int? get pairValue {
    if (!isPair) {
      return null;
    }
    return cards[0].pairValue;
  }

  bool get canSplit => isPair;

  bool get canDouble => cards.length == 2;

  bool get canSurrender => cards.length == 2;

  bool get isBust => bestTotal > 21;
}

enum StrategyAction { hit, stand, doubleDown, split }

extension StrategyActionX on StrategyAction {
  String get shortLabel {
    return switch (this) {
      StrategyAction.hit => 'HIT',
      StrategyAction.stand => 'STAND',
      StrategyAction.doubleDown => 'DOUBLE',
      StrategyAction.split => 'SPLIT',
    };
  }

  IconData get icon {
    return switch (this) {
      StrategyAction.hit => Icons.add_circle_outline_rounded,
      StrategyAction.stand => Icons.pan_tool_alt_rounded,
      StrategyAction.doubleDown => Icons.trending_up_rounded,
      StrategyAction.split => Icons.call_split_rounded,
    };
  }
}

class StrategyRecommendation {
  StrategyRecommendation({
    required this.action,
    required this.reason,
    required this.source,
    this.countDeviationAction,
    this.countDeviationReason,
  });

  final StrategyAction action;
  final String reason;
  final String source;
  final StrategyAction? countDeviationAction;
  final String? countDeviationReason;
}

class _CountDeviation {
  _CountDeviation({required this.action, required this.reason});

  final StrategyAction action;
  final String reason;
}

class BlackjackStrategyEngine {
  static StrategyRecommendation recommend({
    required BlackjackHand hand,
    required CardRank dealerUpCard,
    required double trueCount,
  }) {
    final int dealer = dealerUpCard.dealerValue;
    StrategyAction baseAction;

    if (hand.canSplit) {
      baseAction = _pairAction(hand.pairValue!, dealer);
    } else if (hand.isSoft) {
      baseAction = _softAction(hand.bestTotal, dealer);
    } else {
      baseAction = _hardAction(hand.bestTotal, dealer);
    }

    baseAction = _enforceHandConstraints(baseAction, hand, dealer);

    final _CountDeviation? deviation = _countDeviation(
      hand: hand,
      dealerValue: dealer,
      trueCount: trueCount,
    );

    return StrategyRecommendation(
      action: baseAction,
      reason: _buildReason(hand, dealerUpCard, baseAction),
      source: 'Stratégie de base multi-paquets (S17, DAS).',
      countDeviationAction: deviation?.action,
      countDeviationReason: deviation?.reason,
    );
  }

  static StrategyAction _pairAction(int pairValue, int dealer) {
    switch (pairValue) {
      case 11:
        return StrategyAction.split;
      case 10:
        return StrategyAction.stand;
      case 9:
        if ((dealer >= 2 && dealer <= 6) || dealer == 8 || dealer == 9) {
          return StrategyAction.split;
        }
        return StrategyAction.stand;
      case 8:
        return StrategyAction.split;
      case 7:
        if (dealer >= 2 && dealer <= 7) {
          return StrategyAction.split;
        }
        return StrategyAction.hit;
      case 6:
        if (dealer >= 2 && dealer <= 6) {
          return StrategyAction.split;
        }
        return StrategyAction.hit;
      case 5:
        return _hardAction(10, dealer);
      case 4:
        if (dealer == 5 || dealer == 6) {
          return StrategyAction.split;
        }
        return StrategyAction.hit;
      case 3:
      case 2:
        if (dealer >= 2 && dealer <= 7) {
          return StrategyAction.split;
        }
        return StrategyAction.hit;
      default:
        return StrategyAction.hit;
    }
  }

  static StrategyAction _softAction(int total, int dealer) {
    if (total >= 20) {
      return StrategyAction.stand;
    }
    if (total == 19) {
      if (dealer == 6) {
        return StrategyAction.doubleDown;
      }
      return StrategyAction.stand;
    }
    if (total == 18) {
      if (dealer >= 3 && dealer <= 6) {
        return StrategyAction.doubleDown;
      }
      if (dealer == 2 || dealer == 7 || dealer == 8) {
        return StrategyAction.stand;
      }
      return StrategyAction.hit;
    }
    if (total == 17) {
      if (dealer >= 3 && dealer <= 6) {
        return StrategyAction.doubleDown;
      }
      return StrategyAction.hit;
    }
    if (total == 16 || total == 15) {
      if (dealer >= 4 && dealer <= 6) {
        return StrategyAction.doubleDown;
      }
      return StrategyAction.hit;
    }
    if (total == 14 || total == 13) {
      if (dealer == 5 || dealer == 6) {
        return StrategyAction.doubleDown;
      }
      return StrategyAction.hit;
    }
    return StrategyAction.hit;
  }

  static StrategyAction _hardAction(int total, int dealer) {
    if (total >= 17) {
      return StrategyAction.stand;
    }
    if (total == 16 || total == 15 || total == 14 || total == 13) {
      if (dealer >= 2 && dealer <= 6) {
        return StrategyAction.stand;
      }
      return StrategyAction.hit;
    }
    if (total == 12) {
      if (dealer >= 4 && dealer <= 6) {
        return StrategyAction.stand;
      }
      return StrategyAction.hit;
    }
    if (total == 11) {
      if (dealer == 11) {
        return StrategyAction.hit;
      }
      return StrategyAction.doubleDown;
    }
    if (total == 10) {
      if (dealer >= 2 && dealer <= 9) {
        return StrategyAction.doubleDown;
      }
      return StrategyAction.hit;
    }
    if (total == 9) {
      if (dealer >= 3 && dealer <= 6) {
        return StrategyAction.doubleDown;
      }
      return StrategyAction.hit;
    }
    return StrategyAction.hit;
  }

  static StrategyAction _enforceHandConstraints(
    StrategyAction action,
    BlackjackHand hand,
    int dealerValue,
  ) {
    if (action == StrategyAction.split && !hand.canSplit) {
      if (hand.isSoft) {
        return _softAction(hand.bestTotal, dealerValue);
      }
      return _hardAction(hand.bestTotal, dealerValue);
    }
    if (action == StrategyAction.doubleDown && !hand.canDouble) {
      return StrategyAction.hit;
    }
    return action;
  }

  static String _buildReason(
    BlackjackHand hand,
    CardRank dealerCard,
    StrategyAction action,
  ) {
    final String againstDealer = 'contre ${dealerCard.label} du croupier';
    if (hand.canSplit && action == StrategyAction.split) {
      return 'Paire ${hand.cards.first.label}-${hand.cards.last.label} '
          '$againstDealer: split EV+.';
    }
    if (hand.isSoft) {
      return 'Main soft ${hand.bestTotal} $againstDealer: action optimale.';
    }
    return 'Main dure ${hand.bestTotal} $againstDealer: action optimale.';
  }

  static _CountDeviation? _countDeviation({
    required BlackjackHand hand,
    required int dealerValue,
    required double trueCount,
  }) {
    if (hand.isSoft || hand.isPair || hand.isBust) {
      return null;
    }

    final int total = hand.bestTotal;
    if (total == 16 && dealerValue == 10 && trueCount >= 0) {
      return _CountDeviation(
        action: StrategyAction.stand,
        reason: 'A TC >= 0, rester sur 16 vs 10 peut être meilleur.',
      );
    }
    if (total == 15 && dealerValue == 10 && trueCount >= 4) {
      return _CountDeviation(
        action: StrategyAction.stand,
        reason: 'A TC >= +4, rester sur 15 vs 10 devient EV+.',
      );
    }
    if (total == 10 && dealerValue == 10 && hand.canDouble && trueCount >= 4) {
      return _CountDeviation(
        action: StrategyAction.doubleDown,
        reason: 'A TC >= +4, doubler 10 vs 10 est une déviation classique.',
      );
    }
    if (total == 12 && dealerValue == 3 && trueCount >= 2) {
      return _CountDeviation(
        action: StrategyAction.stand,
        reason: 'A TC >= +2, rester sur 12 vs 3 devient meilleur.',
      );
    }
    if (total == 12 && dealerValue == 2 && trueCount >= 3) {
      return _CountDeviation(
        action: StrategyAction.stand,
        reason: 'A TC >= +3, rester sur 12 vs 2 devient meilleur.',
      );
    }
    return null;
  }
}
