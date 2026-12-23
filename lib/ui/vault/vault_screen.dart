import 'package:material_ui/material_ui.dart';

import '../../core/policy_constants.dart';
import '../../core/types.dart';
import '../../core/vault/vault_repository.dart';
import '../theme.dart';
import '../widgets/liquid_glass_widgets.dart';

class VaultScreen extends StatefulWidget {
  const VaultScreen({
    super.key,
    required this.vaultRepository,
    this.hidePlaintextNotifier,
    this.onAuthenticateReveal,
    this.onShareBackup,
    this.onSaveBackup,
  });

  final VaultRepository vaultRepository;
  final ValueNotifier<bool>? hidePlaintextNotifier;
  final Future<bool> Function({required String reason})? onAuthenticateReveal;
  final Future<void> Function(String path)? onShareBackup;
  final Future<void> Function(String path)? onSaveBackup;

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  final TextEditingController _inputController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  late final AppLifecycleListener _lifecycleListener;
  int _tabIndex = 0; // 0 = custom_words, 1 = allowlist
  bool _revealWords = false;
  bool _biometricAuthInProgress = false;
  bool _loading = true;
  bool _decryptFailed = false;
  bool _multiSelectMode = false;
  String _searchQuery = '';
  final Set<String> _selectedWords = <String>{};
  VaultData _data = VaultData.empty;

  @override
  void initState() {
    super.initState();
    widget.hidePlaintextNotifier?.addListener(_onBackgroundHide);
    _lifecycleListener = AppLifecycleListener(
      onInactive: () => _lockVault(clearInputs: !_biometricAuthInProgress),
      onPause: () => _lockVault(clearInputs: true),
      onHide: () => _lockVault(clearInputs: true),
    );
    _loadVault();
  }

  @override
  void dispose() {
    widget.hidePlaintextNotifier?.removeListener(_onBackgroundHide);
    _lifecycleListener.dispose();
    _inputController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<bool> _requireBiometricAuth(String reason) async {
    final Future<bool> Function({required String reason})? auth =
        widget.onAuthenticateReveal;
    if (auth == null) return true;
    _biometricAuthInProgress = true;
    try {
      return await auth(reason: reason);
    } finally {
      _biometricAuthInProgress = false;
    }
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

  void _lockVault({required bool clearInputs}) {
    if (!mounted) return;
    final bool needsMask = _revealWords;
    final bool needsClear =
        clearInputs &&
        (_inputController.text.isNotEmpty ||
            _searchController.text.isNotEmpty ||
            _searchQuery.isNotEmpty);
    if (!needsMask && !needsClear) return;
    if (clearInputs) {
      _inputController.clear();
      _searchController.clear();
      FocusManager.instance.primaryFocus?.unfocus();
    }
    setState(() {
      _revealWords = false;
      if (clearInputs) {
        _searchQuery = '';
      }
    });
  }

  void _onBackgroundHide() {
    if (widget.hidePlaintextNotifier?.value == true) {
      _lockVault(clearInputs: !_biometricAuthInProgress);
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

  Future<void> _exportBackup() async {
    final TextEditingController passCtrl = TextEditingController();
    String? errText;
    final String? passphrase = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setDialogState) => AlertDialog(
          title: const Text('导出加密备份（.piivault）'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                '请输入至少 8 位口令用于 PBKDF2-HMAC-SHA256 + AES-256-GCM 跨端加密（重装或跨设备恢复必需）。',
                style: TextStyle(fontSize: 12, color: AppTokens.inkSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('input_backup_passphrase'),
                controller: passCtrl,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                decoration: InputDecoration(
                  hintText: '至少 8 位备份口令',
                  errorText: errText,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (passCtrl.text.length <
                    PolicyConstants.vaultBackupMinPassphraseLen) {
                  setDialogState(() => errText = '口令长度需至少 8 位');
                  return;
                }
                Navigator.of(ctx).pop(passCtrl.text);
              },
              child: const Text('生成加密备份'),
            ),
          ],
        ),
      ),
    );
    passCtrl.dispose();
    if (passphrase == null || !mounted) return;

    try {
      final String path = await widget.vaultRepository.exportBackupFile(
        passphrase,
      );
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: AppTokens.cardBg,
        builder: (BuildContext ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Text(
                  '已生成 .piivault 加密备份',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                if (widget.onShareBackup != null)
                  FilledButton.icon(
                    onPressed: () async {
                      Navigator.of(ctx).pop();
                      await widget.onShareBackup!(path);
                    },
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('分享 .piivault 备份文件'),
                  ),
                if (widget.onSaveBackup != null) ...<Widget>[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      Navigator.of(ctx).pop();
                      await widget.onSaveBackup!(path);
                    },
                    icon: const Icon(Icons.save_alt_rounded),
                    label: const Text('保存到本地「文件」'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    } on RedactionException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.errorCode.messageZh)));
      }
    }
  }

  Future<void> _importBackup() async {
    final TextEditingController passCtrl = TextEditingController();
    VaultImportMode mode = VaultImportMode.merge;
    String? errText;
    final ({String passphrase, VaultImportMode mode})? req =
        await showDialog<({String passphrase, VaultImportMode mode})>(
          context: context,
          builder: (BuildContext ctx) => StatefulBuilder(
            builder: (BuildContext ctx, StateSetter setDialogState) =>
                AlertDialog(
                  title: const Text('导入加密备份（.piivault）'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      SegmentedButton<VaultImportMode>(
                        segments: const <ButtonSegment<VaultImportMode>>[
                          ButtonSegment<VaultImportMode>(
                            value: VaultImportMode.merge,
                            label: Text('合并（白名单优先）'),
                          ),
                          ButtonSegment<VaultImportMode>(
                            value: VaultImportMode.replace,
                            label: Text('覆盖'),
                          ),
                        ],
                        selected: <VaultImportMode>{mode},
                        onSelectionChanged: (Set<VaultImportMode> s) =>
                            setDialogState(() => mode = s.first),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        key: const Key('input_import_passphrase'),
                        controller: passCtrl,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: InputDecoration(
                          hintText: '输入导出时的备份口令',
                          errorText: errText,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ],
                  ),
                  actions: <Widget>[
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () {
                        if (passCtrl.text.length <
                            PolicyConstants.vaultBackupMinPassphraseLen) {
                          setDialogState(() => errText = '口令长度需至少 8 位');
                          return;
                        }
                        Navigator.of(ctx)
                            .pop((passphrase: passCtrl.text, mode: mode));
                      },
                      child: const Text('选取 .piivault 文件'),
                    ),
                  ],
                ),
          ),
        );
    passCtrl.dispose();
    if (req == null || !mounted) return;

    try {
      final VaultData? restored = await widget.vaultRepository
          .importBackupFromPicker(req.passphrase, mode: req.mode);
      if (restored != null && mounted) {
        setState(() => _data = restored);
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('词库加密备份已恢复')));
      }
    } on RedactionException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.errorCode.messageZh)));
      }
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

    return GlassPageScaffold(
      appBar: AppBar(
        flexibleSpace: const IosFrostedAppBarBackdrop(),
        title: Text(
          _multiSelectMode ? '已选 ${_selectedWords.length} 项' : '加密词库',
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
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('btn_vault_export_backup'),
                            onPressed: _exportBackup,
                            icon: const Icon(
                              Icons.upload_file_outlined,
                              size: 16,
                            ),
                            label: const Text('导出 .piivault'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('btn_vault_import_backup'),
                            onPressed: _importBackup,
                            icon: const Icon(Icons.download_outlined, size: 16),
                            label: const Text('导入 .piivault'),
                          ),
                        ),
                      ],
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
                                          child: Semantics(
                                            label: '已加密词条',
                                            excludeSemantics: true,
                                            child: Text(
                                              _maskWord(w),
                                              style: const TextStyle(
                                                color: AppTokens.inkPrimary,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w500,
                                              ),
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
