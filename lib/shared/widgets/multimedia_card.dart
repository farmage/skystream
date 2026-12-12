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

class MultimediaCard extends ConsumerWidget {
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
  Widget build(BuildContext context, WidgetRef ref) {
    final isDesktop = context.isDesktop;
    final cardWidth = isDesktop
        ? (isPortrait ? 200.0 : 300.0)
        : (isPortrait ? 130.0 : 200.0);

    final titlePosition = ref.watch(
      generalSettingsProvider.select((s) => s.titlePosition),
    );
    final isInside = titlePosition == 'inside';

    CardRatings? effectiveRatings = ratings;
    final url = itemUrl;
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

    final hasYear = year != null && year! > 0;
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
          tag: heroTag,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: CachedNetworkImage(
              imageUrl: imageUrl ?? '',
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
                sourceAspectRatio: isPortrait
                    ? ImageUtils.posterAspectRatio
                    : ImageUtils.backdropAspectRatio,
              ),
              placeholder: (context, url) =>
                  ShimmerPlaceholder(borderRadius: 12),
              errorWidget: (_, _, _) => ThumbnailErrorPlaceholder(label: title),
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
            year: hasYear ? year : null,
            ratings: hasRatings ? effectiveRatings : null,
            isDesktop: isDesktop,
          )
        : null;

    return RepaintBoundary(
      child: CardsWrapper(
        onTap: onTap,
        focusNode: focusNode,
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
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: titleTextStyle,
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
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: titleTextStyle,
                ),
              ],
            ),
          ),
        ),
      ],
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
