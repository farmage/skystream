import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../core/domain/entity/multimedia_item.dart';
import '../../core/services/hdrezka_card_ratings_service.dart';
import '../../core/utils/image_utils.dart';
import '../../core/utils/responsive_breakpoints.dart';
import '../../features/settings/presentation/general_settings_provider.dart';
import 'cards_wrapper.dart';
import 'shimmer_placeholder.dart';
import 'thumbnail_error_placeholder.dart';

class MultimediaCard extends ConsumerStatefulWidget {
  final String? imageUrl;
  final String title;
  final VoidCallback onTap;
  final String heroTag;
  final bool isPortrait;
  final FocusNode? focusNode;
  final int? year;
  final CardRatings? ratings;
  final String? itemUrl;

  const MultimediaCard({
    super.key,
    required this.imageUrl,
    required this.title,
    required this.onTap,
    required this.heroTag,
    this.isPortrait = true,
    this.focusNode,
    this.year,
    this.ratings,
    this.itemUrl,
  });

  @override
  ConsumerState<MultimediaCard> createState() => _MultimediaCardState();
}

class _MultimediaCardState extends ConsumerState<MultimediaCard> {
  bool _isFocused = false;

  void _handleFocusChange(bool focused) {
    if (_isFocused == focused) return;
    setState(() {
      _isFocused = focused;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = context.isDesktop;
    final cardWidth = isDesktop
        ? (widget.isPortrait ? 200.0 : 300.0)
        : (widget.isPortrait ? 130.0 : 200.0);

    final titlePosition = ref.watch(
      generalSettingsProvider.select((s) => s.titlePosition),
    );
    final isInside = titlePosition == 'inside';

    CardRatings? effectiveRatings = widget.ratings;
    final url = widget.itemUrl;
    if (url != null &&
        url.isNotEmpty &&
        !(effectiveRatings?.hasSourceRatings ?? false) &&
        HdrezkaCardRatingsService.extractTarget(url) != null) {
      final fetched = ref.watch(hdrezkaCardRatingsProvider(url)).asData?.value;
      if (fetched != null && fetched.hasAny) {
        effectiveRatings = effectiveRatings != null
            ? effectiveRatings.merge(fetched)
            : fetched;
      }
    }

    final hasYear = widget.year != null && widget.year! > 0;
    final hasRatings = effectiveRatings != null && effectiveRatings.hasAny;
    final hasMetaOverlay = hasYear || hasRatings;

    // LayoutBuilder, and above the Hero rather than inside it.
    //
    // Above the Hero because a hero flight animates its child's box from card
    // size to full-screen size; a LayoutBuilder inside would recompute the
    // decode bound on every frame of the flight, and every distinct
    // memCacheWidth is a distinct image-cache key, so the flight would decode
    // the poster afresh frame after frame.
    //
    // LayoutBuilder because `cardWidth` is only a request: a grid cell or a
    // rail with an itemExtent hands this card TIGHT constraints, the SizedBox
    // below is overridden, and the card is then painted at a width nobody
    // passed in. Bounding the decode to the width we were actually given is
    // the whole point, so it has to come from the constraints.
    final imageWidget = LayoutBuilder(
      builder: (context, constraints) {
        final boxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : cardWidth;
        return Hero(
          tag: widget.heroTag,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: CachedNetworkImage(
              imageUrl: widget.imageUrl ?? '',
              fit: BoxFit.cover,
              width: double.infinity,
              // Without this the source decodes whole: a `w780` TV/desktop
              // poster is 780x1170 = 3.65 MB of bitmap for a card painted
              // 400 px wide, and a plugin that serves a 2000x3000 poster is
              // 24 MB — half the 50 MB image cache for one card.
              memCacheWidth: ImageUtils.coverDecodeWidth(
                context,
                width: boxWidth,
                height: constraints.maxHeight,
                sourceAspectRatio: widget.isPortrait
                    ? ImageUtils.posterAspectRatio
                    : ImageUtils.backdropAspectRatio,
              ),
              placeholder: (context, url) =>
                  ShimmerPlaceholder(borderRadius: 12),
              errorWidget: (_, _, _) =>
                  ThumbnailErrorPlaceholder(label: widget.title),
            ),
          ),
        );
      },
    );

    final titleTextStyle = TextStyle(
      color: isInside
          ? Colors.white
          : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
      fontSize: isDesktop ? 22 : 14,
      fontWeight: FontWeight.w500,
      shadows: isInside
          ? [
              const Shadow(
                color: Colors.black87,
                blurRadius: 4,
                offset: Offset(0, 1),
              ),
            ]
          : null,
    );

    final metaRow = hasMetaOverlay
        ? _PosterMetaRow(
            year: hasYear ? widget.year : null,
            ratings: hasRatings ? effectiveRatings : null,
            isDesktop: isDesktop,
          )
        : null;

    return RepaintBoundary(
      child: CardsWrapper(
        onTap: widget.onTap,
        focusNode: widget.focusNode,
        onFocusChange: _handleFocusChange,
        scaleFactor: 1.05,
        child: SizedBox(
          width: cardWidth,
          child: isInside
              ? _buildInsideMode(imageWidget, titleTextStyle, metaRow)
              : _buildBelowMode(imageWidget, titleTextStyle, metaRow),
        ),
      ),
    );
  }

  Widget _buildBelowMode(
    Widget imageWidget,
    TextStyle titleTextStyle,
    Widget? metaRow,
  ) {
    final posterBox = metaRow == null
        ? imageWidget
        : Stack(
            fit: StackFit.expand,
            children: [
              imageWidget,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    decoration: const BoxDecoration(
                      borderRadius: BorderRadius.only(
                        bottomLeft: Radius.circular(12),
                        bottomRight: Radius.circular(12),
                      ),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Color(0xB8000000),
                          Color(0xE6000000),
                        ],
                        stops: [0.0, 0.55, 1.0],
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(7, 18, 7, 6),
                    child: metaRow,
                  ),
                ),
              ),
            ],
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: posterBox),
        const SizedBox(height: 8),
        _FocusMarqueeText(
          text: widget.title,
          style: titleTextStyle,
          focused: _isFocused,
        ),
      ],
    );
  }

  Widget _buildInsideMode(
    Widget imageWidget,
    TextStyle titleTextStyle,
    Widget? metaRow,
  ) {
    return Stack(
      children: [
        Positioned.fill(child: imageWidget),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            decoration: const BoxDecoration(
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(12),
                bottomRight: Radius.circular(12),
              ),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
                stops: [0.0, 1.0],
              ),
            ),
            padding: const EdgeInsets.fromLTRB(10, 24, 10, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (metaRow != null) ...[
                  metaRow,
                  const SizedBox(height: 4),
                ],
                _FocusMarqueeText(
                  text: widget.title,
                  style: titleTextStyle,
                  focused: _isFocused,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Smoothly scrolls overflowing single-line titles horizontally while [focused]
/// is true, and falls back to static `TextOverflow.ellipsis` otherwise.
class _FocusMarqueeText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final bool focused;
  final TextAlign textAlign;

  const _FocusMarqueeText({
    required this.text,
    required this.style,
    required this.focused,
    this.textAlign = TextAlign.start,
  });

  @override
  State<_FocusMarqueeText> createState() => _FocusMarqueeTextState();
}

class _FocusMarqueeTextState extends State<_FocusMarqueeText> {
  static const double _pixelsPerSecond = 40.0;
  static const Duration _initialPause = Duration(milliseconds: 600);
  static const Duration _endPause = Duration(milliseconds: 1200);
  static const Duration _returnDuration = Duration(milliseconds: 550);
  static const Duration _loopPause = Duration(milliseconds: 900);

  ScrollController? _scrollController;
  Timer? _timer;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    if (widget.focused) {
      _startMarquee();
    }
  }

  @override
  void didUpdateWidget(covariant _FocusMarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focused != oldWidget.focused ||
        widget.text != oldWidget.text ||
        widget.style != oldWidget.style) {
      if (widget.focused) {
        _startMarquee();
      } else {
        _stopMarquee();
      }
    }
  }

  @override
  void dispose() {
    _stopMarquee();
    _scrollController?.dispose();
    _scrollController = null;
    super.dispose();
  }

  void _startMarquee() {
    _timer?.cancel();
    _timer = null;
    final gen = ++_generation;
    _scrollController ??= ScrollController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || gen != _generation) return;
      final ctrl = _scrollController;
      if (ctrl == null || !ctrl.hasClients) return;
      if (ctrl.offset != 0.0) {
        ctrl.jumpTo(0.0);
      }
      _scheduleForward(gen, _initialPause);
    });
  }

  void _stopMarquee() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    final ctrl = _scrollController;
    if (ctrl != null && ctrl.hasClients && ctrl.offset != 0.0) {
      ctrl.jumpTo(0.0);
    }
  }

  void _scheduleForward(int gen, Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () async {
      if (!mounted || gen != _generation) return;
      final ctrl = _scrollController;
      if (ctrl == null || !ctrl.hasClients) return;
      final maxExtent = ctrl.position.maxScrollExtent;
      if (maxExtent <= 1.0) return;

      final durationMs = ((maxExtent / _pixelsPerSecond) * 1000)
          .round()
          .clamp(600, 12000);
      try {
        await ctrl.animateTo(
          maxExtent,
          duration: Duration(milliseconds: durationMs),
          curve: Curves.linear,
        );
      } catch (_) {
        return;
      }
      if (!mounted || gen != _generation) return;

      _timer = Timer(_endPause, () async {
        if (!mounted || gen != _generation) return;
        final c = _scrollController;
        if (c == null || !c.hasClients) return;
        try {
          await c.animateTo(
            0.0,
            duration: _returnDuration,
            curve: Curves.easeInOut,
          );
        } catch (_) {
          return;
        }
        if (!mounted || gen != _generation) return;
        _scheduleForward(gen, _loopPause);
      });
    });
  }

  bool _doesTextOverflow(BuildContext context, double maxWidth) {
    if (!maxWidth.isFinite || maxWidth <= 0) return false;
    final painter = TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(minWidth: 0, maxWidth: double.infinity);
    final overflows = painter.width > maxWidth + 1.0;
    painter.dispose();
    return overflows;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.focused) {
      return Text(
        widget.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: widget.textAlign,
        style: widget.style,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (!_doesTextOverflow(context, constraints.maxWidth)) {
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.textAlign,
            style: widget.style,
          );
        }
        _scrollController ??= ScrollController();
        return SingleChildScrollView(
          controller: _scrollController,
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          child: Text(
            widget.text,
            maxLines: 1,
            softWrap: false,
            style: widget.style,
          ),
        );
      },
    );
  }
}

class _PosterMetaRow extends StatelessWidget {
  final int? year;
  final CardRatings? ratings;
  final bool isDesktop;

  const _PosterMetaRow({
    required this.year,
    required this.ratings,
    required this.isDesktop,
  });

  static const Color _imdbColor = Color(0xFFF5C518);
  static const Color _kpColor = Color(0xFFFF6B00);
  static const Color _hrColor = Color(0xFF38BDF8);

  String _formatScore(double value) => value.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final fontSize = isDesktop ? 11.0 : 9.5;
    final badges = <Widget>[];
    final r = ratings;
    if (r != null) {
      if (r.imdb != null && r.imdb! > 0) {
        badges.add(
          _RatingPill(
            label: 'IMDb',
            value: _formatScore(r.imdb!),
            accent: _imdbColor,
            fontSize: fontSize,
          ),
        );
      }
      if (r.kinopoisk != null && r.kinopoisk! > 0) {
        badges.add(
          _RatingPill(
            label: 'КП',
            value: _formatScore(r.kinopoisk!),
            accent: _kpColor,
            fontSize: fontSize,
          ),
        );
      }
      if (r.hdrezka != null && r.hdrezka! > 0) {
        badges.add(
          _RatingPill(
            label: 'HR',
            value: _formatScore(r.hdrezka!),
            accent: _hrColor,
            fontSize: fontSize,
          ),
        );
      }
      if (badges.isEmpty && r.generic != null && r.generic! > 0) {
        badges.add(
          _RatingPill(
            label: '★',
            value: _formatScore(r.generic!),
            accent: _imdbColor,
            fontSize: fontSize,
          ),
        );
      }
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (year != null)
          Text(
            year.toString(),
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.92),
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              height: 1.1,
              shadows: const [
                Shadow(
                  color: Colors.black,
                  blurRadius: 3,
                  offset: Offset(0, 1),
                ),
              ],
            ),
          ),
        if (year != null && badges.isNotEmpty) const SizedBox(width: 6),
        if (badges.isNotEmpty)
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < badges.length; i++) ...[
                      if (i > 0) const SizedBox(width: 4),
                      badges[i],
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _RatingPill extends StatelessWidget {
  final String label;
  final String value;
  final Color accent;
  final double fontSize;

  const _RatingPill({
    required this.label,
    required this.value,
    required this.accent,
    required this.fontSize,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: accent.withValues(alpha: 0.55),
          width: 0.7,
        ),
      ),
      child: RichText(
        text: TextSpan(
          style: TextStyle(
            fontSize: fontSize,
            height: 1.05,
            fontWeight: FontWeight.w700,
          ),
          children: [
            TextSpan(
              text: '$label ',
              style: TextStyle(color: accent),
            ),
            TextSpan(
              text: value,
              style: const TextStyle(color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }
}
