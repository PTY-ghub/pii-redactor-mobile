/// Centralized policy constants aligned with docs/designs/pii-redactor-mobile.md.
library;

class PolicyConstants {
  const PolicyConstants._();

  // Hard Fail-Closed Quotas
  static const int maxFileBytes = 50 * 1024 * 1024; // 50 MB
  static const int maxMemoryPipeImageBytes = 25 * 1024 * 1024; // 25 MB
  static const int maxImagePixels = 64000000; // 64 MP
  static const int maxLongEdgePx = 32000;
  static const int maxPdfPages = 30;
  static const int maxBatchFiles = 9;

  // Inference & Export Geometry Parameters
  static const int standardInferenceMaxSide = 2240;
  static const int previewMaxLongEdge = 2048;
  static const int exportMaxLongEdge = 4096;
  static const int pdfMaxPagePixels = 12000000; // 12 MP
  static const int pdfMaxPageSide = 4096;
  static const int tileMaxHeight = 2048;
  static const int tileOverlap = 256;
  static const int pdfRasterDpi = 200;
  static const int pdfJpegQuality = 82;
  static const int jpegExportQuality = 90;
  static const double maskPadPx = 2.0;
  static const double maskMinPadXPx = 2.0;
  static const double maskMinPadYPx = 2.0;
  static const double maskTextPadXRatio = 0.05;
  static const double maskTextPadYRatio = 0.06;
  static const double tileMergeIouThreshold = 0.55;

  // Risk & Detection Thresholds (Android PaddleOCR baseline)
  static const double headerYRatio = 0.28;
  static const double headerOcrConfMin = 0.70;
  static const double pageLowConfThreshold = 0.65;
  static const double pageLowConfRatioMax = 0.20;
  // iOS Apple Vision discrete confidence calibration (Probe 2 Threshold 1):
  // Vision routinely assigns 0.5 to crisp CJK/table lines and 0.3 to tiny UI glyphs.
  static const double visionHeaderOcrConfMin = 0.40;
  static const double visionPageLowConfThreshold = 0.35;
  static const double visionPageLowConfRatioMax = 0.35;
  static const double yunetScoreThresh = 0.75;
  static const double yunetNmsThresh = 0.30;

  // Bounded Export Cache Cleanup
  static const int exportRingBufferMax = 5;
  static const int exportCacheMaxBytes = 100 * 1024 * 1024; // 100 MB
  static const int exportGraceMinutes = 5;

  // Vault Min Lengths & Cross-Platform .piivault Backup / Signing Thresholds
  static const int customWordMinLen = 2;
  static const int allowlistMinLen = 1;
  static const int vaultBackupMinPassphraseLen = 8;
  static const int vaultBackupMaxBytes = 2 * 1024 * 1024;
  static const int provisioningWarnDaysThreshold = 2;

  // Chat Layout Ratios (aligned with desktop chat_ui_detector.py)
  static const double chatTopBarStartRatio = 0.06;
  static const double chatTopBarEndRatio = 0.23;
  static const double chatTopBarFallbackEndRatio = 0.20;
  static const double chatLeftAvatarX0Ratio = 0.015;
  static const double chatLeftAvatarX1Ratio = 0.148;
  static const double chatRightAvatarX0Ratio = 0.85;
  static const double chatRightAvatarX1Ratio = 0.985;
  static const double chatBottomInputProtectRatio = 0.24;
  static const double chatAutoMinAspectRatio = 1.8;

  // Common mobile screenshot widths for auto-chat heuristic
  static const List<int> commonPhoneScreenWidths = <int>[
    720,
    750,
    828,
    1080,
    1125,
    1170,
    1179,
    1200,
    1206,
    1220,
    1242,
    1260,
    1280,
    1284,
    1290,
    1320,
    1440,
  ];

  // Form Anchors (aligned with desktop _ALL_ANCHORS / STRONG_ANCHORS + 就诊人)
  static const List<String> strongAnchors = <String>[
    '姓名',
    '就诊人',
    '患者姓名',
    '受检者',
    '被保险人',
    '投保人',
    '身份证',
    '身份证号',
    '证件号',
    '证件号码',
    '病案号',
    '住院号',
    '门诊号',
    '体检号',
    '医保号',
    '社保号',
    '银行卡号',
    '账号',
    '户名',
    '手机号',
    '联系电话',
  ];

  static const List<String> wideAnchors = <String>[
    '住址',
    '家庭住址',
    '联系地址',
    '地址',
    '学校',
    '就读学校',
    '工作单位',
    '单位名称',
    '公司名称',
    '开户行',
  ];

  static const List<String> allAnchors = <String>[
    ...strongAnchors,
    ...wideAnchors,
    '患者',
    '姓名/性别',
    '联系人',
    '家长姓名',
    '家长电话',
    '电话',
    '手机',
    '邮箱',
    '电子邮箱',
    '微信号',
    '卡号',
    '甲方',
    '乙方',
    '法定代表人',
    '签字',
    '签名',
  ];

  /// Stop headers that terminate rightward anchor extension (NO conf >= 0.80 gate).
  static const List<String> stopHeaders = <String>[
    '性别',
    '年龄',
    '科室',
    '科别',
    '床号',
    '费别',
    '日期',
    '时间',
    '采样时间',
    '报告时间',
    '检验项目',
    '结果',
    '参考值',
    '参考范围',
    '单位',
    '提示',
    '医生',
    '医师',
    '审核',
    '检验者',
    '诊断',
    '临床诊断',
    '标本类型',
    '民族',
    '婚姻',
    '职业',
    '身高',
    '体重',
    '血压',
    '金额',
    '合计',
    '编号',
  ];

  // Closed English form anchor & stop-header wordlists (lowercase, exact phrase match).
  static const List<String> englishStrongAnchors = <String>[
    'full name',
    'legal name',
    'patient name',
    'phone number',
    'mobile number',
    'passport no',
    'passport number',
    'id number',
    'ssn',
    'social security number',
    'tax id',
    'date of birth',
    'dob',
    'account number',
    'iban',
    'routing number',
    'email address',
  ];

  static const List<String> englishWideAnchors = <String>[
    'home address',
    'mailing address',
    'billing address',
    'shipping address',
    'street address',
    'residential address',
  ];

  static const List<String> englishAnchorBlocklist = <String>[
    'username',
    'user name',
    'screen name',
    'display name',
    'file name',
    'filename',
    'host name',
    'hostname',
    'domain name',
    'app name',
    'device name',
    'model name',
    'company name',
    'product name',
    'ip address',
    'mac address',
    'web address',
    'url address',
    'contract address',
    'wallet address',
    'order id',
    'transaction id',
    'apple id',
    'bundle id',
    'message id',
    'session id',
    'request id',
    'tracking number',
    'order number',
    'version number',
    'serial number',
    'build number',
    'port number',
    'page number',
  ];

  static const List<String> englishStopHeaders = <String>[
    'gender',
    'sex',
    'age',
    'date',
    'time',
    'status',
    'amount',
    'total',
    'subtotal',
    'currency',
    'type',
    'category',
    'quantity',
    'qty',
    'price',
    'balance',
    'country',
    'state',
    'city',
    'zip',
    'postal code',
    'notes',
    'remark',
    'description',
  ];

  /// Contextual label keywords for regex_detector contextual PII.
  static const List<String> contextualLabelKeywords = <String>[
    '医保号',
    '社保号',
    '微信号',
    '病案号',
    '门诊号',
    '住院号',
    '体检号',
    '条码号',
    '卡号',
  ];
}
