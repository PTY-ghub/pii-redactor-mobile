import 'package:material_ui/material_ui.dart';

import '../../core/types.dart';
import '../../core/vault/vault_repository.dart';
import '../theme.dart';

class VaultScreen extends StatefulWidget {
  const VaultScreen({
    super.key,
    required this.vaultRepository,
    required this.hidePlaintextNotifier,
    this.onAuthenticateReveal,
  });

  final VaultRepository vaultRepository;
  final ValueNotifier<bool> hidePlaintextNotifier;
  final Future<bool> Function({required String reason})? onAuthenticateReveal;

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  final TextEditingController _inputController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  int _tabIndex = 0; // 0 = custom_words, 1 = allowlist
  bool _revealWords = false;
  bool _loading = true;
  bool _decryptFailed = false;
  bool _multiSelectMode = false;
  String _searchQuery = '';
  final Set<String> _selectedWords = <String>{};
  VaultData _data = VaultData.empty;

  @override
  void initState() {
    super.initState();
    widget.hidePlaintextNotifier.addListener(_onBackgroundHide);
    _loadVault();
  }

  @override
  void dispose() {
    widget.hidePlaintextNotifier.removeListener(_onBackgroundHide);
    _inputController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<bool> _requireBiometricAuth(String reason) async {
    final Future<bool> Function({required String reason})? auth =
        widget.onAuthenticateReveal;
    if (auth == null) return true;
    return auth(reason: reason);
  }

  Future<void> _toggleRevealWords() async {
    if (_revealWords) {
      setState(() => _revealWords = false);
      return;
    }
    final bool ok = await _requireBiometricAuth('验证人脸或指纹以查看词库明文');
    if (!ok || !mounted) return;
    setState(() => _revealWords = true);
  }

  Future<void> _removeSelectedBatch() async {
    if (_selectedWords.isEmpty) return;
    final bool ok = await _requireBiometricAuth('验证人脸或指纹以删除所选词条');
    if (!ok || !mounted) return;
    final Set<String> targets = Set<String>.from(_selectedWords);
    final VaultData updated = _tabIndex == 0
        ? await widget.vaultRepository.removeCustomWordsBatch(targets)
        : await widget.vaultRepository.removeAllowlistBatch(targets);
    if (mounted) {
      setState(() {
        _data = updated;
        _selectedWords.clear();
        _multiSelectMode = false;
      });
    }
  }

  void _onBackgroundHide() {
    if (widget.hidePlaintextNotifier.value && _revealWords && mounted) {
      setState(() => _revealWords = false);
    }
  }

  Future<void> _loadVault() async {
    setState(() {
      _loading = true;
      _decryptFailed = false;
    });
    try {
      final VaultData loaded = await widget.vaultRepository.load();
      if (mounted) {
        setState(() {
          _data = loaded;
          _loading = false;
        });
      }
    } on RedactionException catch (e) {
      if (mounted) {
        setState(() {
          _decryptFailed = e.errorCode == ErrorCode.errVaultDecryptFailed;
          _loading = false;
        });
      }
    }
  }

  Future<void> _addBatch() async {
    final String raw = _inputController.text.trim();
    if (raw.isEmpty) return;
    final VaultData updated = _tabIndex == 0
        ? await widget.vaultRepository.addCustomWordsBatch(raw)
        : await widget.vaultRepository.addAllowlistBatch(raw);
    _inputController.clear();
    if (mounted) {
      setState(() => _data = updated);
    }
  }

  Future<void> _removeWord(String word) async {
    final bool ok = await _requireBiometricAuth('验证人脸或指纹以删除词条');
    if (!ok || !mounted) return;
    final VaultData updated = _tabIndex == 0
        ? await widget.vaultRepository.removeCustomWord(word)
        : await widget.vaultRepository.removeAllowlistWord(word);
    if (mounted) {
      setState(() => _data = updated);
    }
  }

  Future<void> _confirmResetVault() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('确认重置加密词库？'),
        content: const Text('原加密文件已损坏或无法验证完整性，重置将清空旧词库并重新初始化硬件密钥加密存储。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认重置'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.vaultRepository.resetVault();
      await _loadVault();
    }
  }

  String _maskWord(String word) {
    if (_revealWords) return word;
    if (word.length <= 2) return '••';
    return '${word[0]}${'•' * (word.length - 2)}${word[word.length - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final List<String> allItems = _tabIndex == 0
        ? _data.customWords
        : _data.allowlist;
    final String queryLower = _searchQuery.trim().toLowerCase();
    final List<String> items = queryLower.isEmpty
        ? allItems
        : allItems
              .where((w) => w.toLowerCase().contains(queryLower))
              .toList(growable: false);

    return Scaffold(
      backgroundColor: AppTokens.shellBg,
      appBar: AppBar(
        title: Text(
          _multiSelectMode ? '已选 ${_selectedWords.length} 项' : '硬件加密私有词库',
        ),
        actions: <Widget>[
          if (_multiSelectMode) ...<Widget>[
            TextButton(
              key: const Key('btn_vault_select_all'),
              onPressed: () {
                setState(() {
                  if (_selectedWords.length == items.length &&
                      items.isNotEmpty) {
                    _selectedWords.clear();
                  } else {
                    _selectedWords
                      ..clear()
                      ..addAll(items);
                  }
                });
              },
              child: Text(
                _selectedWords.length == items.length && items.isNotEmpty
                    ? '取消全选'
                    : '全选',
              ),
            ),
            IconButton(
              key: const Key('btn_vault_batch_delete'),
              tooltip: '批量删除',
              onPressed: _selectedWords.isEmpty ? null : _removeSelectedBatch,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
            IconButton(
              tooltip: '退出多选',
              onPressed: () => setState(() {
                _multiSelectMode = false;
                _selectedWords.clear();
              }),
              icon: const Icon(Icons.close_rounded),
            ),
          ] else ...<Widget>[
            if (allItems.isNotEmpty)
              IconButton(
                key: const Key('btn_vault_multiselect'),
                tooltip: '多选批量删除',
                onPressed: () => setState(() {
                  _multiSelectMode = true;
                  _selectedWords.clear();
                }),
                icon: const Icon(Icons.checklist_rounded),
              ),
            IconButton(
              key: const Key('btn_vault_reveal'),
              tooltip: _revealWords ? '隐藏明文' : '显示明文',
              onPressed: _toggleRevealWords,
              icon: Icon(
                _revealWords
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
              ),
            ),
          ],
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _decryptFailed
            ? _buildDecryptFailedView()
            : Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SegmentedButton<int>(
                      segments: <ButtonSegment<int>>[
                        ButtonSegment<int>(
                          value: 0,
                          label: Text('敏感词 (${_data.customWords.length})'),
                        ),
                        ButtonSegment<int>(
                          value: 1,
                          label: Text('白名单 (${_data.allowlist.length})'),
                        ),
                      ],
                      selected: <int>{_tabIndex},
                      onSelectionChanged: (Set<int> s) => setState(() {
                        _tabIndex = s.first;
                        _selectedWords.clear();
                        _multiSelectMode = false;
                      }),
                    ),
                    const SizedBox(height: 12),

                    // Keep incognito IME flag while allowing full Chinese IME composition/candidates.
                    TextField(
                      key: const Key('input_vault_words'),
                      controller: _inputController,
                      keyboardType: TextInputType.multiline,
                      enableIMEPersonalizedLearning: false,
                      maxLines: 2,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: AppTokens.cardBg,
                        hintText: _tabIndex == 0
                            ? '敏感词（换行或逗号分隔）'
                            : '白名单词条（换行或逗号分隔）',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppTokens.radiusCard,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton(
                      key: const Key('btn_vault_add'),
                      onPressed: _addBatch,
                      child: Text(_tabIndex == 0 ? '加密写入敏感词' : '加密写入白名单'),
                    ),
                    if (allItems.length >= 2) ...<Widget>[
                      const SizedBox(height: 10),
                      TextField(
                        key: const Key('input_vault_search'),
                        controller: _searchController,
                        keyboardType: TextInputType.text,
                        enableIMEPersonalizedLearning: false,
                        onChanged: (String v) =>
                            setState(() => _searchQuery = v),
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: AppTokens.cardBg,
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 18,
                          ),
                          hintText: '搜索词条',
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  tooltip: '清空搜索',
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _searchQuery = '');
                                  },
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 18,
                                  ),
                                )
                              : null,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusCard,
                            ),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),

                    Expanded(
                      child: items.isEmpty
                          ? Center(
                              child: Text(
                                allItems.isEmpty ? '暂无词条' : '无匹配词条',
                                style: const TextStyle(
                                  color: AppTokens.inkMuted,
                                  fontSize: 13,
                                ),
                              ),
                            )
                          : ListView.separated(
                              itemCount: items.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (BuildContext ctx, int idx) {
                                final String w = items[idx];
                                final bool checked = _selectedWords.contains(w);
                                return InkWell(
                                  borderRadius: BorderRadius.circular(
                                    AppTokens.radiusCard,
                                  ),
                                  onLongPress: () => setState(() {
                                    _multiSelectMode = true;
                                    _selectedWords.add(w);
                                  }),
                                  onTap: _multiSelectMode
                                      ? () => setState(() {
                                          if (checked) {
                                            _selectedWords.remove(w);
                                          } else {
                                            _selectedWords.add(w);
                                          }
                                        })
                                      : null,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: checked
                                          ? AppTokens.recessedBg
                                          : AppTokens.cardBg,
                                      borderRadius: BorderRadius.circular(
                                        AppTokens.radiusCard,
                                      ),
                                      border: Border.all(
                                        color: checked
                                            ? AppTokens.inkPrimary
                                            : AppTokens.borderSubtle,
                                      ),
                                    ),
                                    child: Row(
                                      children: <Widget>[
                                        if (_multiSelectMode)
                                          Checkbox(
                                            value: checked,
                                            onChanged: (bool? v) =>
                                                setState(() {
                                                  if (v == true) {
                                                    _selectedWords.add(w);
                                                  } else {
                                                    _selectedWords.remove(w);
                                                  }
                                                }),
                                          ),
                                        Expanded(
                                          child: Text(
                                            _maskWord(w),
                                            style: const TextStyle(
                                              color: AppTokens.inkPrimary,
                                              fontSize: 15,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                        if (!_multiSelectMode)
                                          IconButton(
                                            tooltip: '删除',
                                            onPressed: () => _removeWord(w),
                                            icon: const Icon(
                                              Icons.delete_outline_rounded,
                                              color: AppTokens.inkMuted,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildDecryptFailedView() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Icon(
            Icons.gpp_bad_outlined,
            size: 56,
            color: AppTokens.dangerRed,
          ),
          const SizedBox(height: 16),
          Text(
            ErrorCode.errVaultDecryptFailed.messageZh,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppTokens.dangerRed,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton(
            key: const Key('btn_reset_vault'),
            onPressed: _confirmResetVault,
            child: const Text('确认重置词库'),
          ),
        ],
      ),
    );
  }
}
