import 'dart:convert';
import 'dart:typed_data';

enum GuestDropMode {
  lanHotspot('离线热点/局域网直传', '零流量 · 路人扫码即刻下原图'),
  cloudRelay('5G 公网临时快传', '免连热点 · 扫码直接阅后即焚取图');

  const GuestDropMode(this.label, this.subtitle);

  final String label;
  final String subtitle;
}

/// Guest Drop delivery quality tier (Opus v0.5.2 §1):
/// - In 5G Cloud Relay mode: 3 tiers (`fast2k` / `hd4k` / `original`)
/// - In Offline Hotspot mode: 2 tiers (`hd4k` shown as `高清原图` / `original` as `原片`)
enum GuestDropQuality {
  fast2k('fast2k', '极速 2K', 2048, 88),
  hd4k('hd4k', '高清 4K', 4096, 92),
  original('original', '原片', 0, 100);

  const GuestDropQuality(this.id, this.cloudLabel, this.maxEdgePx, this.jpegQuality);

  final String id;
  final String cloudLabel;
  final int maxEdgePx;
  final int jpegQuality;

  bool get isOriginal => this == GuestDropQuality.original;

  static GuestDropQuality fromId(String? raw) {
    return switch (raw?.trim()) {
      'hd4k' => GuestDropQuality.hd4k,
      'original' || 'raw' => GuestDropQuality.original,
      _ => GuestDropQuality.fast2k,
    };
  }
}

/// Optional social portfolio badge shown on the guest pickup page (never WeChat).
class PhotographerCard {
  const PhotographerCard({
    this.enabled = false,
    this.displayName = '',
    this.platform = '小红书',
    this.handle = '',
    this.bio = '',
    this.stampOnWatermarkFrame = false,
  });

  final bool enabled;
  final String displayName;
  final String platform;
  final String handle;
  final String bio;
  final bool stampOnWatermarkFrame;

  bool get isConfigured => displayName.trim().isNotEmpty;

  bool get hasVisibleContent =>
      enabled &&
      (displayName.trim().isNotEmpty || handle.trim().isNotEmpty);

  /// Normalized handle without any leading `@` (saved cleanly per v0.5.1 §4.2).
  String get normalizedHandle {
    var trimmed = handle.trim();
    while (trimmed.startsWith('@')) {
      trimmed = trimmed.substring(1).trim();
    }
    return trimmed;
  }

  /// Display-ready handle always prefixed with a single `@` (empty when blank).
  String get formattedHandle =>
      normalizedHandle.isEmpty ? '' : '@$normalizedHandle';

  /// Compact watermark corner credit line (`Photo by 署名 · 平台 @ID`).
  String get watermarkCreditText {
    final name = displayName.trim();
    final handlePart = formattedHandle;
    final social = [
      if (platform.trim().isNotEmpty) platform.trim(),
      if (handlePart.isNotEmpty) handlePart,
    ].join(' ');
    if (name.isEmpty && social.isEmpty) return '';
    if (name.isEmpty) return 'Photo · $social';
    if (social.isEmpty) return 'Photo by $name';
    return 'Photo by $name · $social';
  }

  PhotographerCard copyWith({
    bool? enabled,
    String? displayName,
    String? platform,
    String? handle,
    String? bio,
    bool? stampOnWatermarkFrame,
  }) {
    return PhotographerCard(
      enabled: enabled ?? this.enabled,
      displayName: displayName ?? this.displayName,
      platform: platform ?? this.platform,
      handle: handle ?? this.handle,
      bio: bio ?? this.bio,
      stampOnWatermarkFrame:
          stampOnWatermarkFrame ?? this.stampOnWatermarkFrame,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'enabled': enabled,
        'displayName': displayName,
        'platform': platform,
        'handle': normalizedHandle,
        'bio': bio,
        'stampOnWatermarkFrame': stampOnWatermarkFrame,
      };

  factory PhotographerCard.fromJson(Map<String, Object?> map) {
    return PhotographerCard(
      enabled: map['enabled'] == true,
      displayName: map['displayName']?.toString() ?? '',
      platform: map['platform']?.toString() ?? '小红书',
      handle: map['handle']?.toString() ?? '',
      bio: map['bio']?.toString() ?? '',
      stampOnWatermarkFrame: map['stampOnWatermarkFrame'] == true,
    );
  }
}

class GuestDropPhoto {
  GuestDropPhoto({
    required this.id,
    required this.filename,
    required this.mimeType,
    Uint8List? bytes,
    this.filePath,
    this.byteLength,
    this.cameraModel,
    this.exposureSummary,
    this.filterName,
    this.downloadCount = 0,
  }) : bytes = bytes ?? Uint8List(0);

  final String id;
  final String filename;
  final String mimeType;
  final Uint8List bytes;
  final String? filePath;
  final int? byteLength;
  final String? cameraModel;
  final String? exposureSummary;
  final String? filterName;
  int downloadCount;

  bool get hasDiskFile => filePath != null && filePath!.isNotEmpty;

  int get effectiveByteLength => byteLength ?? bytes.length;

  String get formattedSize {
    final len = effectiveByteLength;
    if (len < 1024 * 1024) {
      return '${(len / 1024).toStringAsFixed(0)} KB';
    }
    return '${(len / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

/// Zero-CDN mobile-first HTML5 pickup gallery served to strangers scanning the QR.
abstract final class GuestDropHtmlBuilder {
  static String buildPickupPageHtml({
    required String token,
    required List<GuestDropPhoto> photos,
    required DateTime expiresAt,
    required PhotographerCard photographerCard,
    bool embeddedPreviewDataUri = false,
  }) {
    final safeToken = Uri.encodeComponent(token);
    final expiryText = _formatExpiry(expiresAt);

    final cardsBuffer = StringBuffer();
    for (final p in photos) {
      final safeId = Uri.encodeComponent(p.id);
      final fileUrl = '/drop/$safeToken/file/$safeId';
      final src = embeddedPreviewDataUri
          ? 'data:${p.mimeType};base64,${base64Encode(p.bytes)}'
          : fileUrl;
      final dlHref = embeddedPreviewDataUri ? src : '$fileUrl?dl=1';

      cardsBuffer.writeln('''
      <article class="card">
        <div class="thumb-wrap">
          <img src="$src" alt="${_esc(p.filename)}" loading="lazy" />
        </div>
        <div class="meta">
          <div class="row-top">
            <span class="fname">${_esc(p.filename)}</span>
            <span class="fsize">${_esc(p.formattedSize)}</span>
          </div>
          <div class="badges">
            ${p.cameraModel != null && p.cameraModel!.isNotEmpty ? '<span class="badge">${_esc(p.cameraModel!)}</span>' : ''}
            ${p.exposureSummary != null && p.exposureSummary!.isNotEmpty ? '<span class="badge">${_esc(p.exposureSummary!)}</span>' : ''}
            ${p.filterName != null && p.filterName!.isNotEmpty ? '<span class="badge accent">${_esc(p.filterName!)}</span>' : ''}
          </div>
          <div class="ios-save-hint" hidden>iPhone 请直接长按上方大图 → 选择「存储到“照片”」直存相册</div>
          <a class="dl-btn" href="$dlHref" download="${_esc(p.filename)}">保存原图到手机</a>
        </div>
      </article>''');
    }

    final displayHandle = photographerCard.formattedHandle;
    final headerCreditParts = <String>[
      if (photographerCard.displayName.trim().isNotEmpty)
        photographerCard.displayName.trim(),
      if (displayHandle.isNotEmpty)
        '${photographerCard.platform} $displayHandle'
      else if (photographerCard.platform.trim().isNotEmpty)
        photographerCard.platform.trim(),
    ];
    final headerCreatorHtml =
        photographerCard.hasVisibleContent && headerCreditParts.isNotEmpty
            ? '<div class="header-credit">Photo by <strong>${_esc(headerCreditParts.join(' · '))}</strong></div>'
            : '';
    final creatorHtml = photographerCard.hasVisibleContent
        ? '''
    <section class="creator">
      <div class="creator-title">摄影师名片 · ${_esc(photographerCard.platform)}</div>
      <div class="creator-name">${_esc(photographerCard.displayName.isEmpty ? 'ShutterDrop 摄影师' : photographerCard.displayName)}</div>
      ${displayHandle.isNotEmpty ? '<div class="creator-handle"><code id="creator-handle">${_esc(displayHandle)}</code><button id="copy-handle-btn" type="button" onclick="copyHandle()">复制主页号</button></div>' : ''}
      ${photographerCard.bio.trim().isNotEmpty ? '<p class="creator-bio">${_esc(photographerCard.bio.trim())}</p>' : ''}
    </section>'''
        : '';

    return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
  <title>ShutterDrop 现场取图</title>
  <style>
    :root { color-scheme: light; }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
      background: #FAF9F6;
      color: #1E1D1B;
      padding: 20px 16px 40px;
      line-height: 1.65;
      -webkit-font-smoothing: antialiased;
    }
    .wrap { max-width: 560px; margin: 0 auto; }
    header {
      background: #FFFFFF;
      border: 1px solid rgba(24, 24, 27, 0.08);
      border-radius: 16px;
      padding: 20px;
      margin-bottom: 16px;
      box-shadow: 0 1px 2px rgba(24, 24, 27, 0.04), 0 6px 20px rgba(24, 24, 27, 0.03);
    }
    .brand {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      flex-wrap: wrap;
      font-weight: 700;
      font-size: 18px;
      letter-spacing: -0.01em;
      color: #1E1D1B;
    }
    .brand span.pill {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      font-size: 12px;
      font-weight: 600;
      color: #1E1D1B;
      background: #F3F1EC;
      border: 1px solid rgba(24, 24, 27, 0.08);
      padding: 4px 10px;
      border-radius: 9999px;
      font-variant-numeric: tabular-nums;
    }
    .brand span.pill::before {
      content: "";
      display: inline-block;
      width: 6px;
      height: 6px;
      border-radius: 9999px;
      background: #2D7A4F;
      flex-shrink: 0;
    }
    .sub {
      margin: 10px 0 0;
      font-size: 13px;
      line-height: 1.65;
      color: #6B6862;
      font-variant-numeric: tabular-nums;
    }
    .header-credit {
      margin-top: 10px;
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 5px 11px;
      border-radius: 999px;
      background: #F4EFE6;
      border: 1px solid rgba(24, 24, 27, 0.08);
      color: #4B463F;
      font-size: 12px;
    }
    .header-credit strong { color: #1E1D1B; font-weight: 700; }
    .card {
      background: #FFFFFF;
      border: 1px solid rgba(24, 24, 27, 0.08);
      border-radius: 16px;
      overflow: hidden;
      margin-bottom: 16px;
      box-shadow: 0 1px 2px rgba(24, 24, 27, 0.04), 0 6px 20px rgba(24, 24, 27, 0.03);
    }
    .thumb-wrap {
      background: #F3F1EC;
      text-align: center;
      border-bottom: 1px solid rgba(24, 24, 27, 0.06);
    }
    .thumb-wrap img {
      display: block;
      width: 100%;
      max-height: 70vh;
      object-fit: contain;
    }
    .meta { padding: 16px 20px 20px; }
    .row-top {
      display: flex;
      justify-content: space-between;
      align-items: baseline;
      gap: 12px;
      margin-bottom: 10px;
    }
    .fname {
      font-weight: 700;
      font-size: 14px;
      color: #1E1D1B;
      word-break: break-all;
    }
    .fsize {
      font-size: 12px;
      color: #6B6862;
      white-space: nowrap;
      font-variant-numeric: tabular-nums;
    }
    .badges {
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      margin-bottom: 14px;
      font-variant-numeric: tabular-nums;
    }
    .badge {
      font-size: 11px;
      font-weight: 500;
      padding: 3px 9px;
      border-radius: 8px;
      background: #F3F1EC;
      border: 1px solid rgba(24, 24, 27, 0.08);
      color: #6B6862;
    }
    .badge.accent {
      color: #C85A32;
      background: #F6EBE5;
      border-color: rgba(200, 90, 50, 0.22);
      font-weight: 600;
    }
    .ios-save-hint {
      margin-bottom: 10px;
      padding: 10px 12px;
      border-radius: 10px;
      background: #FFF4E5;
      border: 1px solid rgba(200, 90, 50, 0.28);
      color: #8A3918;
      font-size: 12.5px;
      font-weight: 600;
      line-height: 1.5;
    }
    body.is-ios .dl-btn {
      background: transparent;
      color: #6B6862;
      border: 1px solid rgba(24, 24, 27, 0.16);
      font-size: 12.5px;
      padding: 9px 14px;
    }
    .dl-btn {
      display: block;
      width: 100%;
      text-align: center;
      text-decoration: none;
      background: #1E1D1B;
      color: #FAF9F6;
      font-weight: 600;
      font-size: 14px;
      padding: 12px 16px;
      border-radius: 10px;
      transition: background-color 160ms ease, transform 160ms ease;
    }
    .dl-btn:hover { background: #33312E; }
    .dl-btn:active { transform: scale(0.99); }
    .dl-btn:focus-visible {
      outline: 2px solid #C85A32;
      outline-offset: 2px;
    }
    .creator {
      background: #FFFFFF;
      border: 1px solid rgba(24, 24, 27, 0.08);
      border-radius: 16px;
      padding: 20px;
      margin-top: 8px;
      box-shadow: 0 1px 2px rgba(24, 24, 27, 0.04);
    }
    .creator-title {
      font-size: 12px;
      color: #C85A32;
      font-weight: 600;
    }
    .creator-name {
      font-size: 16px;
      font-weight: 700;
      color: #1E1D1B;
      margin-top: 4px;
    }
    .creator-handle {
      display: flex;
      align-items: center;
      flex-wrap: wrap;
      gap: 8px;
      margin-top: 10px;
    }
    .creator-handle code {
      background: #F3F1EC;
      border: 1px solid rgba(24, 24, 27, 0.08);
      color: #1E1D1B;
      padding: 5px 10px;
      border-radius: 8px;
      font-size: 13px;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    }
    .creator-handle button {
      border: 1px solid rgba(24, 24, 27, 0.14);
      background: #FFFFFF;
      color: #1E1D1B;
      padding: 5px 12px;
      border-radius: 8px;
      font-size: 12px;
      font-weight: 600;
      cursor: pointer;
      transition: background-color 160ms ease, transform 160ms ease;
    }
    .creator-handle button:hover { background: #F3F1EC; }
    .creator-handle button:active { transform: scale(0.98); }
    .creator-handle button:focus-visible {
      outline: 2px solid #C85A32;
      outline-offset: 2px;
    }
    .creator-bio {
      margin: 10px 0 0;
      font-size: 13px;
      color: #6B6862;
      line-height: 1.65;
    }
    footer {
      text-align: center;
      color: #9A968E;
      font-size: 11px;
      margin-top: 20px;
    }
    @media (prefers-reduced-motion: reduce) {
      .dl-btn, .creator-handle button { transition: none; }
      .dl-btn:active, .creator-handle button:active { transform: none; }
    }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <div class="brand">
        <span>ShutterDrop 现场送图</span>
        <span class="pill">共 ${photos.length} 张 · 无需加好友</span>
      </div>
      <p class="sub">
        点击下方按钮保存无压缩原图；iPhone Safari 也可长按图片选择「存储到“照片”」。链接将于 ${_esc(expiryText)} 自动失效。
      </p>
      $headerCreatorHtml
    </header>
    $cardsBuffer
    $creatorHtml
    <footer>Powered by ShutterDrop · Direct Photo Drop</footer>
  </div>
  <script>
    (function() {
      var ua = navigator.userAgent || '';
      var isIos = /iP(hone|ad|od)/.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
      if (isIos) {
        document.body.classList.add('is-ios');
        var hints = document.querySelectorAll('.ios-save-hint');
        for (var i = 0; i < hints.length; i++) {
          hints[i].hidden = false;
        }
        var btns = document.querySelectorAll('.dl-btn');
        for (var j = 0; j < btns.length; j++) {
          btns[j].textContent = '或下载原文件到「文件」App';
        }
      }
    })();
    function copyHandle() {
      var el = document.getElementById('creator-handle');
      var btn = document.getElementById('copy-handle-btn');
      if (!el) return;
      if (navigator.clipboard) {
        navigator.clipboard.writeText(el.innerText).then(function() {
          if (btn) {
            btn.textContent = '已复制';
            setTimeout(function() { btn.textContent = '复制主页号'; }, 1600);
          }
        }).catch(function() {});
      }
    }
  </script>
</body>
</html>''';
  }

  static String _formatExpiry(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  static String _esc(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }
}
