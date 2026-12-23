import 'package:core_domain/core_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:vault_domain/vault_domain.dart';

import '../../theme/responsive_layout.dart';
import '../common/bookmark_toggle_button.dart';

/// Result returned when the user selects a saved chat, a specific search hit,
/// or taps "Yeni Sohbet" inside [ChatHistorySheet].
sealed class ChatHistorySheetResult {
  const ChatHistorySheetResult();
}

final class ChatHistoryNewChat extends ChatHistorySheetResult {
  const ChatHistoryNewChat();
}

final class ChatHistoryOpenSession extends ChatHistorySheetResult {
  const ChatHistoryOpenSession({
    required this.sessionId,
    this.targetTurnIndex,
  });

  final String sessionId;
  final int? targetTurnIndex;
}

/// Shows the responsive local chat history & cross-chat FTS5 search modal sheet.
Future<ChatHistorySheetResult?> showChatHistorySheet({
  required BuildContext context,
  required ChatHistoryPort chatHistoryPort,
  PersonalVaultPort? vaultPort,
  String? activeSessionId,
  bool initialFocusSearch = false,
  VoidCallback? onSessionsChanged,
  VoidCallback? onVaultChanged,
  ValueChanged<String>? onSessionDeleted,
}) {
  return showModalBottomSheet<ChatHistorySheetResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => ChatHistorySheet(
      chatHistoryPort: chatHistoryPort,
      vaultPort: vaultPort,
      activeSessionId: activeSessionId,
      initialFocusSearch: initialFocusSearch,
      onSessionsChanged: onSessionsChanged,
      onVaultChanged: onVaultChanged,
      onSessionDeleted: onSessionDeleted,
    ),
  );
}

class ChatHistorySheet extends StatefulWidget {
  const ChatHistorySheet({
    super.key,
    required this.chatHistoryPort,
    this.vaultPort,
    this.activeSessionId,
    this.initialFocusSearch = false,
    this.onSessionsChanged,
    this.onVaultChanged,
    this.onSessionDeleted,
  });

  final ChatHistoryPort chatHistoryPort;
  final PersonalVaultPort? vaultPort;
  final String? activeSessionId;
  final bool initialFocusSearch;
  final VoidCallback? onSessionsChanged;
  final VoidCallback? onVaultChanged;
  final ValueChanged<String>? onSessionDeleted;

  @override
  State<ChatHistorySheet> createState() => _ChatHistorySheetState();
}

class _ChatHistorySheetState extends State<ChatHistorySheet> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  List<ChatSessionSummary> _sessions = const <ChatSessionSummary>[];
  List<ChatSearchHit> _searchHits = const <ChatSearchHit>[];
  Set<String> _savedSessionIds = <String>{};
  bool _loadingSessions = true;
  bool _searching = false;
  int _searchSeq = 0;

  String get _query => _searchController.text.trim();

  @override
  void initState() {
    super.initState();
    _loadSessions();
    _loadSavedSessions();
    _searchController.addListener(_onQueryChanged);
  }

  Future<void> _loadSavedSessions() async {
    final port = widget.vaultPort;
    if (port == null) return;
    final res = await port.listSavedChatSessions();
    if (!mounted) return;
    if (res
        case Success<List<SavedChatSession>, DomainFailure>(:final value)) {
      setState(() {
        _savedSessionIds = value.map((s) => s.sessionId).toSet();
      });
    }
  }

  Future<void> _toggleSaveSession(ChatSessionSummary session) async {
    final port = widget.vaultPort;
    if (port == null) return;
    final isSaved = _savedSessionIds.contains(session.sessionId);
    if (isSaved) {
      final res = await port.deleteChatSessionBookmark(session.sessionId);
      if (res.isFailure) return;
      if (mounted) {
        setState(() {
          _savedSessionIds = Set<String>.from(_savedSessionIds)
            ..remove(session.sessionId);
        });
      }
    } else {
      final res = await port.saveChatSessionBookmark(
        sessionId: session.sessionId,
        savedAtUtc: DateTime.now().toUtc(),
      );
      if (res.isFailure) return;
      if (mounted) {
        setState(() {
          _savedSessionIds = Set<String>.from(_savedSessionIds)
            ..add(session.sessionId);
        });
      }
    }
    widget.onVaultChanged?.call();
  }

  @override
  void dispose() {
    _searchController.removeListener(_onQueryChanged);
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _loadSessions() async {
    final res = await widget.chatHistoryPort.listChatSessions(limit: 200);
    if (!mounted) return;
    setState(() {
      _loadingSessions = false;
      _sessions = res is Success<List<ChatSessionSummary>, DomainFailure>
          ? res.value
          : const <ChatSessionSummary>[];
    });
  }

  void _onQueryChanged() {
    final q = _query;
    final seq = ++_searchSeq;
    if (q.isEmpty) {
      setState(() {
        _searching = false;
        _searchHits = const <ChatSearchHit>[];
      });
      return;
    }
    setState(() => _searching = true);
    _runSearch(q, seq);
  }

  Future<void> _runSearch(String query, int seq) async {
    final res = await widget.chatHistoryPort.searchChats(query, limit: 60);
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _searching = false;
      _searchHits = res is Success<List<ChatSearchHit>, DomainFailure>
          ? res.value
          : const <ChatSearchHit>[];
    });
  }

  Future<void> _deleteSession(ChatSessionSummary session) async {
    AppResponsive.dismissKeyboard(_searchFocusNode);
    final isBookmarked = _savedSessionIds.contains(session.sessionId);
    if (isBookmarked) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Kayıtlı Sohbeti Sil?'),
          content: const Text(
            'Bu sohbet Kaydedilenler\'e eklendi. Silerseniz Kaydedilenler\'den de kaldırılır; tek tek kaydettiğiniz AI yanıtları ise güvende kalır.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Vazgeç'),
            ),
            FilledButton(
              key: const Key('confirm_delete_saved_chat_button'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Sil'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    await widget.chatHistoryPort.deleteChatSession(session.sessionId);
    if (isBookmarked) {
      setState(() {
        _savedSessionIds = Set<String>.from(_savedSessionIds)
          ..remove(session.sessionId);
      });
      widget.onVaultChanged?.call();
    }
    widget.onSessionDeleted?.call(session.sessionId);
    widget.onSessionsChanged?.call();
    if (!mounted) return;
    await _loadSessions();
    if (_query.isNotEmpty) {
      final seq = ++_searchSeq;
      await _runSearch(_query, seq);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final maxHeight = layout.modalMaxHeight(fraction: 0.88);
    final bottomInset = layout.viewInsets.bottom;

    return KeyboardDismissScope(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: maxHeight,
            maxWidth: 720,
          ),
          child: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _buildHeader(context, theme, layout),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    layout.horizontalPadding,
                    4,
                    layout.horizontalPadding,
                    10,
                  ),
                  child: _buildSearchField(theme),
                ),
                const Divider(height: 1),
                Expanded(
                  child: _query.isEmpty
                      ? _buildSessionsBody(theme, layout)
                      : _buildSearchResultsBody(theme, layout),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ThemeData theme,
    AppResponsive layout,
  ) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        layout.horizontalPadding,
        0,
        layout.isExtraCompact ? 4 : 8,
        6,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              'Eski Sohbetler',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (layout.isExtraCompact
                      ? theme.textTheme.titleMedium
                      : theme.textTheme.titleLarge)
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          TextButton.icon(
            key: const Key('chat_history_new_chat_button'),
            onPressed: () {
              AppResponsive.dismissKeyboard(_searchFocusNode);
              Navigator.of(context).pop(const ChatHistoryNewChat());
            },
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.symmetric(
                horizontal: layout.isExtraCompact ? 6 : 10,
              ),
            ),
            icon: const Icon(Icons.add_comment_outlined, size: 18),
            label: Text(layout.isExtraCompact ? 'Yeni' : 'Yeni Sohbet'),
          ),
          IconButton(
            tooltip: 'Kapat',
            visualDensity: layout.isExtraCompact
                ? VisualDensity.compact
                : VisualDensity.standard,
            onPressed: () {
              AppResponsive.dismissKeyboard(_searchFocusNode);
              Navigator.of(context).pop();
            },
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchField(ThemeData theme) {
    return TextField(
      key: const Key('chat_history_search_input'),
      controller: _searchController,
      focusNode: _searchFocusNode,
      autofocus: widget.initialFocusSearch,
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.search,
      onSubmitted: (_) => AppResponsive.dismissKeyboard(_searchFocusNode),
      onTapOutside: (_) => AppResponsive.dismissKeyboard(_searchFocusNode),
      decoration: InputDecoration(
        hintText: 'Tüm sohbetlerde ara (ör. tevekkül, sabır)...',
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: _query.isNotEmpty
            ? IconButton(
                tooltip: 'Temizle',
                onPressed: () {
                  _searchController.clear();
                },
                icon: const Icon(Icons.close_rounded, size: 18),
              )
            : null,
        isDense: true,
        filled: true,
        fillColor:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
      ),
    );
  }

  Widget _buildSessionsBody(ThemeData theme, AppResponsive layout) {
    if (_loadingSessions) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_sessions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.history_rounded,
                size: 40,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 10),
              Text(
                'Henüz kayıtlı sohbetin yok',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Sohbetlerin yalnızca bu cihazda güvenle saklanır; hesap açman gerekmez.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final groups = _groupByDate(_sessions, DateTime.now());
    final items = <Widget>[];
    for (final entry in groups) {
      items.add(
        Padding(
          padding: EdgeInsets.fromLTRB(
            layout.horizontalPadding,
            14,
            layout.horizontalPadding,
            6,
          ),
          child: Text(
            entry.label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.outline,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
      for (final session in entry.sessions) {
        final isActive = session.sessionId == widget.activeSessionId;
        items.add(
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: layout.horizontalPadding,
              vertical: 3,
            ),
            child: Card(
              elevation: 0,
              color: isActive
                  ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
                  : theme.colorScheme.surfaceContainerLow,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: Key('chat_session_item_${session.sessionId}'),
                onTap: () {
                  AppResponsive.dismissKeyboard(_searchFocusNode);
                  Navigator.of(context).pop(
                    ChatHistoryOpenSession(sessionId: session.sessionId),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    session.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (isActive) ...<Widget>[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: theme.colorScheme.primary
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      'Açık',
                                      style:
                                          theme.textTheme.labelSmall?.copyWith(
                                        color: theme.colorScheme.primary,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (session.lastMessagePreview.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 4),
                              Text(
                                session.lastMessagePreview,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  height: 1.35,
                                ),
                              ),
                            ],
                            const SizedBox(height: 6),
                            Text(
                              '${session.turnCount} mesaj · ${_formatShortDate(session.updatedAtUtc.toLocal())}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.outline,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (widget.vaultPort != null)
                        BookmarkToggleButton(
                          key: Key('bookmark_chat_${session.sessionId}'),
                          isSaved: _savedSessionIds.contains(session.sessionId),
                          iconSize: 20,
                          visualDensity: VisualDensity.compact,
                          unsavedTooltip: 'Sohbeti Kaydet',
                          savedTooltip: 'Sohbeti Kayıttan Kaldır',
                          onPressed: () => _toggleSaveSession(session),
                        ),
                      IconButton(
                        key: Key('delete_chat_${session.sessionId}'),
                        tooltip: 'Sohbeti Sil',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _deleteSession(session),
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 20,
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.only(bottom: 20),
      children: items,
    );
  }

  Widget _buildSearchResultsBody(ThemeData theme, AppResponsive layout) {
    if (_searching) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_searchHits.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.search_off_rounded,
                size: 38,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 10),
              Text(
                '"$_query" için eski sohbetlerde eşleşme bulunamadı.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        layout.horizontalPadding,
        10,
        layout.horizontalPadding,
        20,
      ),
      itemCount: _searchHits.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final hit = _searchHits[index];
        return Card(
          elevation: 0,
          color: theme.colorScheme.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: Key('chat_search_hit_${hit.sessionId}_${hit.turnIndex}'),
            onTap: () {
              AppResponsive.dismissKeyboard(_searchFocusNode);
              Navigator.of(context).pop(
                ChatHistoryOpenSession(
                  sessionId: hit.sessionId,
                  targetTurnIndex: hit.turnIndex,
                ),
              );
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          hit.sessionTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: hit.matchedInQuestion
                              ? theme.colorScheme.primaryContainer
                              : theme.colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          hit.matchedInQuestion ? 'Sen' : 'NurAI',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  _buildHighlightedSnippet(
                    text: hit.matchedSnippet,
                    query: _query,
                    baseStyle: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.4,
                        ) ??
                        const TextStyle(fontSize: 13),
                    highlightStyle: TextStyle(
                      backgroundColor:
                          theme.colorScheme.primary.withValues(alpha: 0.22),
                      color: theme.colorScheme.onSurface,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _formatShortDate(hit.turnCreatedAtUtc.toLocal()),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHighlightedSnippet({
    required String text,
    required String query,
    required TextStyle baseStyle,
    required TextStyle highlightStyle,
  }) {
    final normQuery = _foldTurkish(query).trim();
    final tokens = normQuery
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty || text.isEmpty) {
      return Text(text, style: baseStyle, maxLines: 3, overflow: TextOverflow.ellipsis);
    }

    final foldedChars = <String>[];
    final origOffsets = <int>[];
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code == 0x0307) continue;
      foldedChars.add(_foldTurkishChar(text[i]));
      origOffsets.add(i);
    }
    final folded = foldedChars.join();
    final matched = List<bool>.filled(text.length, false);

    for (final token in tokens) {
      var startIdx = 0;
      while (true) {
        final found = folded.indexOf(token, startIdx);
        if (found < 0) break;
        final endFolded = found + token.length;
        final origStart = origOffsets[found];
        final origEnd =
            endFolded < origOffsets.length ? origOffsets[endFolded] : text.length;
        for (var k = origStart; k < origEnd; k++) {
          matched[k] = true;
        }
        startIdx = found + token.length;
      }
    }

    final spans = <TextSpan>[];
    var i = 0;
    while (i < text.length) {
      final isHit = matched[i];
      var j = i + 1;
      while (j < text.length && matched[j] == isHit) {
        j++;
      }
      spans.add(
        TextSpan(
          text: text.substring(i, j),
          style: isHit ? highlightStyle : null,
        ),
      );
      i = j;
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );
  }

  static List<({String label, List<ChatSessionSummary> sessions})> _groupByDate(
    List<ChatSessionSummary> sessions,
    DateTime nowLocal,
  ) {
    final todayStart = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
    final yesterdayStart = todayStart.subtract(const Duration(days: 1));
    final weekStart = todayStart.subtract(const Duration(days: 7));

    final today = <ChatSessionSummary>[];
    final yesterday = <ChatSessionSummary>[];
    final thisWeek = <ChatSessionSummary>[];
    final older = <ChatSessionSummary>[];

    for (final s in sessions) {
      final local = s.updatedAtUtc.toLocal();
      if (!local.isBefore(todayStart)) {
        today.add(s);
      } else if (!local.isBefore(yesterdayStart)) {
        yesterday.add(s);
      } else if (!local.isBefore(weekStart)) {
        thisWeek.add(s);
      } else {
        older.add(s);
      }
    }

    final result = <({String label, List<ChatSessionSummary> sessions})>[];
    if (today.isNotEmpty) result.add((label: 'Bugün', sessions: today));
    if (yesterday.isNotEmpty) result.add((label: 'Dün', sessions: yesterday));
    if (thisWeek.isNotEmpty) result.add((label: 'Bu Hafta', sessions: thisWeek));
    if (older.isNotEmpty) result.add((label: 'Daha Önce', sessions: older));
    return result;
  }

  static String _formatShortDate(DateTime local) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year} ${two(local.hour)}:${two(local.minute)}';
  }

  static String _foldTurkish(String input) {
    final buf = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final code = input.codeUnitAt(i);
      if (code == 0x0307) continue;
      buf.write(_foldTurkishChar(input[i]));
    }
    return buf.toString();
  }

  static String _foldTurkishChar(String ch) {
    switch (ch) {
      case 'İ':
      case 'I':
      case 'ı':
      case 'i':
      case 'î':
      case 'Î':
      case 'ì':
      case 'Ì':
      case 'í':
      case 'Í':
        return 'i';
      case 'ç':
      case 'Ç':
        return 'c';
      case 'ğ':
      case 'Ğ':
        return 'g';
      case 'ö':
      case 'Ö':
        return 'o';
      case 'ş':
      case 'Ş':
        return 's';
      case 'ü':
      case 'Ü':
      case 'û':
      case 'Û':
      case 'ù':
      case 'Ù':
      case 'ú':
      case 'Ú':
        return 'u';
      case 'â':
      case 'Â':
      case 'à':
      case 'À':
      case 'á':
      case 'Á':
        return 'a';
      default:
        return ch.toLowerCase();
    }
  }
}
