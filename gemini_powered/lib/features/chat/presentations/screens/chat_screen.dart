import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:uuid/uuid.dart';
import 'package:testing/features/chat/presentations/screens/settings_screen.dart';
import 'package:testing/core/theme/app_theme.dart';
import 'package:testing/core/widgets/aether_logo.dart';
// import 'package:testing/features/chat/presentations/screens/widgets/animated_orb.dart';
import 'package:testing/features/chat/data/repositories/chat_repository.dart';
import 'package:testing/features/chat/data/repositories/services/ai_service.dart';
import 'package:testing/features/chat/domain/models/chat_conversation.dart';
import 'package:testing/features/chat/domain/models/chat_message.dart';
import 'package:testing/features/chat/presentations/widgets/typing_indicator.dart';

class ChatScreen extends StatefulWidget {
  final ChatRepository? chatRepository;
  final AiService? aiService;

  const ChatScreen({super.key, this.chatRepository, this.aiService});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _messageController = TextEditingController();

  final ScrollController _scrollController = ScrollController();

  final Uuid _uuid = const Uuid();

  late final ChatRepository _chatRepository =
      widget.chatRepository ?? ChatRepository();

  late final AiService _aiService = widget.aiService ?? AiService();

  /// Tracks an in-progress SSE subscription so we can cancel it if the user
  /// taps the Stop button or navigates away.
  StreamSubscription<String>? _aiSubscription;
  Completer<void>? _activeStreamCompleter;

  late final FocusNode _composerFocusNode = FocusNode(
    onKeyEvent: (node, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.enter &&
          !HardwareKeyboard.instance.isShiftPressed &&
          (kIsWeb ||
              defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.linux)) {
        _sendMessage();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
  );

  final List<ChatMessage> _messages = [];

  List<ChatConversation> _conversations = [];

  String? _currentConversationId;

  bool _isLoadingHistory = false;
  bool _isSendingMessage = false;

  /// True while Aether AI is streaming a response (dots are visible).
  bool _isAiTyping = false;

  @override
  void initState() {
    super.initState();
    _loadConversations();
  }

  // Load all saved conversations from SQLite.
  Future<void> _loadConversations() async {
    if (mounted) {
      setState(() {
        _isLoadingHistory = true;
      });
    }

    try {
      final conversations = await _chatRepository.getConversations();

      if (!mounted) return;

      setState(() {
        _conversations = conversations;
        _isLoadingHistory = false;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _isLoadingHistory = false;
      });

      debugPrint('Error loading conversations: $error');
    }
  }

  // Send the user's message then stream an AI response.
  Future<void> _sendMessage() async {
    final message = _messageController.text.trim();

    if (message.isEmpty || _isSendingMessage) return;

    setState(() {
      _isSendingMessage = true;
    });

    try {
      final now = DateTime.now().toUtc();

      // ── 1. Create a conversation if one is not currently active ───────────────
      if (_currentConversationId == null) {
        final conversationId = _uuid.v4();

        final conversation = ChatConversation(
          id: conversationId,
          title: message.length > 40
              ? '${message.substring(0, 40)}...'
              : message,
          createdAt: now,
          updatedAt: now,
        );

        await _chatRepository.createConversation(conversation);
        _currentConversationId = conversationId;
      }

      // ── 2. Build & persist the user message ───────────────────────────────────
      final userMessage = ChatMessage(
        id: _uuid.v4(),
        content: message,
        role: MessageRole.user,
        createdAt: now,
        status: MessageStatus.sent,
      );

      await _chatRepository.saveMessage(_currentConversationId!, userMessage);

      if (!mounted) return;

      // Show the user message in the UI immediately.
      setState(() {
        _messages.add(userMessage);
        _messageController.clear();
      });

      _scrollToBottom();

      // ── 3. Add a placeholder for the AI reply (shows typing indicator) ────────
      final assistantPlaceholder = ChatMessage(
        id: _uuid.v4(),
        content: '',
        role: MessageRole.assistant,
        createdAt: DateTime.now().toUtc(),
        status: MessageStatus.pending,
      );

      setState(() {
        _isAiTyping = true;
        _messages.add(assistantPlaceholder);
      });

      _scrollToBottom();

      // ── 4. Stream the AI response ──────────────────────────────────────────────
      // Exclude the empty placeholder and any prior failed/empty bubbles so
      // follow-up turns always have clean alternating context.
      final historyToSend = _messages
          .where(
            (m) =>
                m.id != assistantPlaceholder.id &&
                m.status != MessageStatus.failed &&
                m.content.trim().isNotEmpty,
          )
          .toList();

      String accumulated = '';
      bool streamErrored = false;

      // Cancel any previous subscription (safety net).
      await _aiSubscription?.cancel();
      if (_activeStreamCompleter != null &&
          !_activeStreamCompleter!.isCompleted) {
        _activeStreamCompleter!.complete();
      }

      final completer = Completer<void>();
      _activeStreamCompleter = completer;

      _aiSubscription = _aiService
          .streamResponse(messages: historyToSend)
          .listen(
            (chunk) {
              if (!mounted) return;
              accumulated += chunk;

              // Replace the placeholder with the growing response text.
              final idx = _messages.indexWhere(
                (m) => m.id == assistantPlaceholder.id,
              );
              if (idx != -1) {
                setState(() {
                  _messages[idx] = assistantPlaceholder.copyWith(
                    content: accumulated,
                  );
                });
              }

              _scrollToBottom();
            },
            onError: (Object error) {
              debugPrint('[ChatScreen] AI stream error: $error');
              streamErrored = true;
              if (!completer.isCompleted) completer.complete();
            },
            onDone: () {
              if (!completer.isCompleted) completer.complete();
            },
            cancelOnError: true,
          );

      // Wait for stream to finish (or be stopped).
      await completer.future;

      if (!mounted) return;

      // ── 5. Finalise & persist the assistant message ───────────────────────────
      final idx = _messages.indexWhere((m) => m.id == assistantPlaceholder.id);

      if (streamErrored || accumulated.trim().isEmpty) {
        // Only overwrite the placeholder if the user didn't already stop it.
        if (idx != -1 && _messages[idx].status == MessageStatus.pending) {
          setState(() {
            _messages[idx] = assistantPlaceholder.copyWith(
              content: 'Something went wrong. Please try again.',
              status: MessageStatus.failed,
            );
          });

          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Aether AI could not respond. Please try again.'),
            ),
          );
        }
      } else {
        // Stream succeeded — save the final assistant message to SQLite.
        final finalAssistantMessage = assistantPlaceholder.copyWith(
          content: accumulated,
          status: MessageStatus.sent,
        );

        await _chatRepository.saveMessage(
          _currentConversationId!,
          finalAssistantMessage,
        );

        if (!mounted) return;

        if (idx != -1) {
          setState(() {
            _messages[idx] = finalAssistantMessage;
          });
        }
      }

      await _loadConversations();
      _scrollToBottom();
    } catch (error) {
      if (!mounted) return;

      debugPrint('[ChatScreen] Error sending message: $error');

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Unable to send message. Please try again.'),
        ),
      );
    } finally {
      _aiSubscription = null;
      _activeStreamCompleter = null;
      if (mounted) {
        setState(() {
          _isSendingMessage = false;
          _isAiTyping = false;
        });
      }
    }
  }

  /// Cancels the current AI stream. Called when the user taps Stop.
  Future<void> _stopStreaming() async {
    await _aiSubscription?.cancel();
    _aiSubscription = null;

    if (_activeStreamCompleter != null &&
        !_activeStreamCompleter!.isCompleted) {
      _activeStreamCompleter!.complete();
    }

    if (!mounted) return;

    setState(() {
      _isAiTyping = false;
      _isSendingMessage = false;

      // If the last message is a still-pending assistant placeholder, mark it.
      if (_messages.isNotEmpty &&
          _messages.last.role == MessageRole.assistant &&
          _messages.last.status == MessageStatus.pending) {
        final last = _messages.last;
        _messages[_messages.length - 1] = last.copyWith(
          content: last.content.isEmpty ? '(stopped)' : last.content,
          status: MessageStatus.sent,
        );
      }
    });
  }

  // Open a previously saved conversation.
  Future<void> _openConversation(ChatConversation conversation) async {
    try {
      final messages = await _chatRepository.getMessages(conversation.id);

      if (!mounted) return;

      setState(() {
        _currentConversationId = conversation.id;

        _messages
          ..clear()
          ..addAll(messages);
      });

      Navigator.pop(context);

      _scrollToBottom();
    } catch (error) {
      if (!mounted) return;

      debugPrint('Error opening conversation: $error');

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to open this conversation.')),
      );
    }
  }

  Future<void> _deleteConversation(ChatConversation conversation) async {
    // Ask the user to confirm deletion.
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Delete conversation?'),
          content: Text(
            'Are you sure you want to delete '
            '"${conversation.title}"? '
            'This action cannot be undone.',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext, false);
              },
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Delete', style: TextStyle(color: Colors.red)),
            ),
          ],
        );
      },
    );

    if (shouldDelete != true) return;

    try {
      // Delete from the local database.
      await _chatRepository.deleteConversation(conversation.id);

      if (!mounted) return;

      setState(() {
        // Remove the conversation from the visible list.
        _conversations.removeWhere((item) => item.id == conversation.id);

        // If the deleted conversation is currently open,
        // return to the welcome screen.
        if (_currentConversationId == conversation.id) {
          _currentConversationId = null;
          _messages.clear();
          _messageController.clear();
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Conversation deleted successfully.')),
      );
    } catch (error) {
      debugPrint('Error deleting conversation: $error');

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to delete conversation.')),
      );
    }
  }

  // Start a new conversation without deleting saved chats.
  void _startNewChat({bool closeDrawer = false}) {
    setState(() {
      _messages.clear();
      _messageController.clear();
      _currentConversationId = null;
    });

    if (closeDrawer) {
      Navigator.pop(context);
    }
  }

  // Scroll to the latest message.
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    _aiSubscription?.cancel();
    if (_activeStreamCompleter != null &&
        !_activeStreamCompleter!.isCompleted) {
      _activeStreamCompleter!.complete();
    }
    _composerFocusNode.dispose();
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: _buildChatHistoryDrawer(),

      appBar: AppBar(
        leading: Builder(
          builder: (context) => IconButton(
            onPressed: () {
              Scaffold.of(context).openDrawer();
            },
            icon: const Icon(Icons.menu_rounded),
            tooltip: 'Chat history',
          ),
        ),

        title: const Row(
          children: [AetherLogo(size: 28), SizedBox(width: 10), Text('Aether')],
        ),

        actions: [
          IconButton(
            onPressed: _startNewChat,
            icon: const Icon(Icons.add),
            tooltip: 'New chat',
          ),
          const SizedBox(width: 8),
        ],
      ),

      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _messages.isEmpty
                  ? _buildWelcomeScreen()
                  : _buildMessageList(),
            ),
            _buildMessageInput(),
          ],
        ),
      ),
    );
  }

  // Chat history navigation drawer.
  Widget _buildChatHistoryDrawer() {
    return Drawer(
      backgroundColor: AppTheme.surface,
      width: MediaQuery.sizeOf(context).width * 0.82,

      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),

              child: Row(
                children: [
                  const AetherLogo(size: 28),

                  const SizedBox(width: 10),

                  const Text(
                    'Aether',
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
                  ),

                  const Spacer(),

                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),

            // New chat button.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),

              child: SizedBox(
                width: double.infinity,

                child: OutlinedButton.icon(
                  onPressed: () {
                    _startNewChat(closeDrawer: true);
                  },

                  icon: const Icon(Icons.add),
                  label: const Text('New chat'),

                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.primary,
                    side: BorderSide(
                      color: AppTheme.primary.withValues(alpha: 0.5),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ),

            const Padding(
              padding: EdgeInsets.fromLTRB(20, 28, 20, 12),

              child: Text(
                'RECENT CHATS',
                style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),

            // Display saved conversations.
            Expanded(child: _buildConversationList()),

            const Divider(height: 1),

            ListTile(
              leading: const Icon(Icons.settings_outlined),
              title: const Text('Settings'),
              onTap: () {
                Navigator.pop(context);

                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const SettingsScreen(),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  // Recent conversation list.
  Widget _buildConversationList() {
    if (_isLoadingHistory) {
      return const Center(
        child: CircularProgressIndicator(color: AppTheme.primary),
      );
    }

    if (_conversations.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(20),

          child: Text(
            'Your conversations will appear here.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
          ),
        ),
      );
    }

    return ListView.builder(
      itemCount: _conversations.length,

      itemBuilder: (context, index) {
        final conversation = _conversations[index];

        final isSelected = conversation.id == _currentConversationId;

        return ListTile(
          selected: isSelected,

          selectedTileColor: AppTheme.primary.withValues(alpha: 0.10),

          leading: const Icon(Icons.chat_bubble_outline, size: 19),

          trailing: IconButton(
            icon: const Icon(
              Icons.delete_outline,
              color: Colors.redAccent,
              size: 20,
            ),
            tooltip: 'Delete conversation',
            onPressed: () {
              _deleteConversation(conversation);
            },
          ),

          title: Text(
            conversation.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14),
          ),

          onTap: () {
            _openConversation(conversation);
          },
        );
      },
    );
  }

  // Welcome screen shown before the first message.
  Widget _buildWelcomeScreen() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'What can I help you with?',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 27,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.5,
                ),
              ),

              const SizedBox(height: 12),

              const Text(
                'Ask a question, explore an idea, or start something new.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: AppTheme.textSecondary,
                  height: 1.5,
                ),
              ),

              const SizedBox(height: 36),

              // Top row: moves from right to left.
              _AnimatedSuggestionRow(
                reverse: false,
                suggestions: const [
                  'Explore with AI',
                  'Suggest an idea',
                  'Explain a concept',
                  'Research a topic',
                  'Compare options',
                  'Learn something new',
                ],
                onSelected: _useSuggestion,
              ),

              const SizedBox(height: 14),

              // Bottom row: moves from left to right.
              _AnimatedSuggestionRow(
                reverse: true,
                suggestions: const [
                  'Draft a message',
                  'Write some code',
                  'Summarise a text',
                  'Plan my day',
                  'Solve a problem',
                  'Generate ideas',
                ],
                onSelected: _useSuggestion,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Put a selected suggestion into the message composer.
  void _useSuggestion(String suggestion) {
    setState(() {
      _messageController.text = suggestion;
      _messageController.selection = TextSelection.collapsed(
        offset: suggestion.length,
      );
    });
  }

  // Display messages.
  Widget _buildMessageList() {
    return ListView.builder(
      controller: _scrollController,

      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),

      // Extra slot at the end for the typing indicator while AI is composing.
      itemCount: _messages.length + (_isAiTyping ? 1 : 0),

      itemBuilder: (context, index) {
        // The last slot is the typing indicator while AI is composing.
        if (_isAiTyping && index == _messages.length) {
          return const TypingIndicator();
        }

        final message = _messages[index];

        // A pending (streaming) assistant message shows the growing text.
        // If it's still empty (first chunk hasn't arrived yet), skip the
        // bubble — the TypingIndicator already occupies that position.
        if (message.role == MessageRole.assistant &&
            message.status == MessageStatus.pending &&
            message.content.isEmpty) {
          return const SizedBox.shrink();
        }

        return Align(
          alignment: message.isUser
              ? Alignment.centerRight
              : Alignment.centerLeft,

          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.8,
            ),

            margin: const EdgeInsets.only(bottom: 16),

            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),

            decoration: BoxDecoration(
              color: message.isUser
                  ? AppTheme.primary.withValues(alpha: 0.15)
                  : AppTheme.surface,

              borderRadius: BorderRadius.circular(20).copyWith(
                bottomRight: message.isUser
                    ? const Radius.circular(5)
                    : const Radius.circular(20),

                bottomLeft: message.isUser
                    ? const Radius.circular(20)
                    : const Radius.circular(5),
              ),
            ),

            child: Column(
              crossAxisAlignment: message.isUser
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (message.isUser)
                  SelectableText(
                    message.content,
                    style: const TextStyle(fontSize: 15, height: 1.5),
                  )
                else
                  SelectionArea(
                    child: MarkdownBody(
                      data: message.content,
                      shrinkWrap: true,
                      styleSheet: MarkdownStyleSheet(
                        p: const TextStyle(
                          fontSize: 15,
                          height: 1.5,
                          color: Colors.white,
                        ),
                        strong: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                        em: const TextStyle(
                          fontStyle: FontStyle.italic,
                          color: Colors.white,
                        ),
                        listBullet: const TextStyle(
                          fontSize: 15,
                          color: AppTheme.primary,
                        ),
                        code: TextStyle(
                          fontSize: 13.5,
                          backgroundColor: Colors.white.withValues(alpha: 0.08),
                          color: AppTheme.primary,
                        ),
                        codeblockDecoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),

                // Show a small "failed" badge on errored messages.
                if (message.status == MessageStatus.failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          size: 13,
                          color: Colors.redAccent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Failed to send',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.redAccent.shade100,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  // Message composer.
  Widget _buildMessageInput() {
    return Container(
      width: double.infinity,

      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),

      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
      ),

      child: Container(
        padding: const EdgeInsets.only(left: 16, right: 6, top: 4, bottom: 4),

        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(24),

          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        ),

        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,

          children: [
            Expanded(
              child: TextField(
                controller: _messageController,
                focusNode: _composerFocusNode,

                minLines: 1,
                maxLines: 5,

                keyboardType: TextInputType.multiline,

                textCapitalization: TextCapitalization.sentences,

                textInputAction: TextInputAction.newline,

                onSubmitted: (_) => _sendMessage(),

                style: const TextStyle(fontSize: 15, height: 1.4),

                decoration: const InputDecoration(
                  hintText: 'Message Aether...',

                  hintStyle: TextStyle(color: AppTheme.textSecondary),

                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,

                  contentPadding: EdgeInsets.symmetric(vertical: 12),

                  isDense: true,
                ),
              ),
            ),

            const SizedBox(width: 8),

            Padding(
              padding: const EdgeInsets.only(bottom: 2),

              // Show a Stop button while streaming; Send button otherwise.
              child: _isAiTyping
                  ? IconButton.filled(
                      onPressed: _stopStreaming,
                      tooltip: 'Stop generating',
                      style: IconButton.styleFrom(
                        backgroundColor: AppTheme.surface,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(44, 44),
                        shape: const CircleBorder(),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.2),
                        ),
                      ),
                      icon: const Icon(Icons.stop_rounded, size: 20),
                    )
                  : IconButton.filled(
                      onPressed: _isSendingMessage ? null : _sendMessage,

                      tooltip: 'Send message',

                      style: IconButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.black,
                        minimumSize: const Size(44, 44),
                        shape: const CircleBorder(),
                      ),

                      icon: _isSendingMessage
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.black,
                              ),
                            )
                          : const Icon(Icons.arrow_upward),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AnimatedSuggestionRow extends StatefulWidget {
  final List<String> suggestions;
  final ValueChanged<String> onSelected;
  final bool reverse;

  const _AnimatedSuggestionRow({
    required this.suggestions,
    required this.onSelected,
    required this.reverse,
  });

  @override
  State<_AnimatedSuggestionRow> createState() => _AnimatedSuggestionRowState();
}

class _AnimatedSuggestionRowState extends State<_AnimatedSuggestionRow> {
  final ScrollController _scrollController = ScrollController();

  bool _isAnimating = false;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startAnimation();
    });
  }

  Future<void> _startAnimation() async {
    if (_isAnimating) return;

    _isAnimating = true;

    while (mounted) {
      await WidgetsBinding.instance.endOfFrame;

      if (!mounted) break;

      if (!_scrollController.hasClients) {
        await Future.delayed(const Duration(milliseconds: 300));
        continue;
      }

      final position = _scrollController.position;

      final maxExtent = position.maxScrollExtent;

      if (maxExtent <= 0) {
        await Future.delayed(const Duration(milliseconds: 300));
        continue;
      }

      // Calculate the width of one complete suggestion sequence.
      final distance = (maxExtent + position.viewportDimension) / 2;

      final target = distance.clamp(0.0, maxExtent);

      if (widget.reverse) {
        // Bottom row moves from left to right.
        _scrollController.jumpTo(target);

        await _scrollController.animateTo(
          0,
          duration: const Duration(seconds: 22),
          curve: Curves.linear,
        );
      } else {
        // Top row moves from right to left.
        _scrollController.jumpTo(0);

        await _scrollController.animateTo(
          target,
          duration: const Duration(seconds: 22),
          curve: Curves.linear,
        );
      }

      if (!mounted) break;

      await Future.delayed(const Duration(milliseconds: 100));
    }

    _isAnimating = false;
  }

  Widget _buildSuggestion(String suggestion) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: () => widget.onSelected(suggestion),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: Text(
            suggestion,
            style: const TextStyle(
              fontSize: 13,
              color: Colors.white,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSuggestionSequence(double minWidth) {
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: widget.suggestions.map((suggestion) {
          return _buildSuggestion(suggestion);
        }).toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final sequence = _buildSuggestionSequence(constraints.maxWidth * 1.15);

        return SizedBox(
          height: 52,
          child: ListView(
            controller: _scrollController,
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              sequence,
              const SizedBox(width: 16),
              sequence,
              const SizedBox(width: 16),
            ],
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }
}
