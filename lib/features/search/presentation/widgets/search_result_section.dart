import 'dart:async';

import 'package:flutter/foundation.dart';
import '../../../cloudstream/presentation/cloudstream_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skystream/core/utils/responsive_breakpoints.dart';

import 'package:skystream/core/extensions/extension_manager.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/router/app_router.dart';
import 'package:skystream/core/services/hdrezka_collections_service.dart';
import 'package:skystream/core/utils/image_fallbacks.dart';
import 'package:skystream/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:skystream/shared/widgets/multimedia_card.dart';

import '../search_sources.dart';
import 'search_source_tag.dart';
import 'stamp_in_label.dart';
import 'bouncy_entry_animation.dart';

class SearchResultSection extends ConsumerStatefulWidget {
  final String providerName;
  final String providerId;
  final List<MultimediaItem> results;
  final List<HdrezkaCollection> collections;
  final void Function(HdrezkaCollection collection)? onCollectionTap;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final FocusNode? firstCardFocusNode;

  /// The system the section comes from, which its tag names.
  final SearchSourceKind kind;

  /// Opens the section's results in their own system's pages; without one,
  /// they open on the details page.
  final SearchSource? source;

  SearchResultSection({
    super.key,
    required this.providerName,
    required this.providerId,
    required this.results,
    this.collections = const [],
    this.onCollectionTap,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.firstCardFocusNode,
    SearchSourceKind? kind,
    this.source,
  }) : kind =
           kind ??
           (CloudStreamBadge.isCloudStream(providerId)
               ? SearchSourceKind.cloudstream
               : SearchSourceKind.skystream);

  @override
  ConsumerState<SearchResultSection> createState() =>
      _SearchResultSectionState();
}

class _SearchResultSectionState extends ConsumerState<SearchResultSection> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.results.isEmpty && widget.collections.isEmpty) {
      return const SizedBox.shrink();
    }

    final isLarge = context.isTabletOrLarger;
    // Matching MediaHorizontalList/ContinueWatchingSection dimensions
    final double listHeight = isLarge ? 350.0 : 230.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header with Blue Accent Style
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StampInLabel(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              widget.providerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: isLarge ? 24 : 20,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                          _buildDebugTag(context, ref),
                          const SizedBox(width: 8),
                          SearchSourceTag(widget.kind),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      width: isLarge ? 30 : 20,
                      height: 3,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    if (widget.subtitle != null &&
                        widget.subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        widget.subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isLarge ? 14 : 13,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.onAction != null && widget.actionLabel != null)
                TextButton.icon(
                  onPressed: widget.onAction,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(widget.actionLabel!),
                ),
            ],
          ),
        ),

        if (widget.collections.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: SizedBox(
              height: isLarge ? 72.0 : 62.0,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                scrollDirection: Axis.horizontal,
                itemCount: widget.collections.length,
                separatorBuilder: (_, _) => SizedBox(width: isLarge ? 14 : 10),
                itemBuilder: (context, cIndex) {
                  final collection = widget.collections[cIndex];
                  return _CollectionBannerCard(
                    collection: collection,
                    isLarge: isLarge,
                    focusNode: cIndex == 0 ? widget.firstCardFocusNode : null,
                    onTap: () => widget.onCollectionTap?.call(collection),
                  );
                },
              ),
            ),
          ),
        ],

        if (widget.results.isNotEmpty)
          SizedBox(
            height: listHeight,
            child: DesktopScrollWrapper(
              controller: _scrollController,
              child: Builder(
                builder: (context) {
                  final double cardWidth = isLarge ? 200.0 : 130.0;
                  final double spacing = isLarge ? 24.0 : 12.0;

                  return ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: widget.results.length,
                    itemExtent: cardWidth + spacing,
                    clipBehavior: Clip.none,
                    itemBuilder: (context, rIndex) {
                      final item = widget.results[rIndex];
                      final uniqueTag =
                          'search_${widget.providerId}_${item.url}_$rIndex';

                      return Padding(
                        padding: EdgeInsets.only(right: spacing),
                        child: BouncyEntryAnimation(
                          delay: Duration(milliseconds: rIndex * 50),
                          child: MultimediaCard(
                            key: ValueKey(item.url),
                            imageUrl: AppImageFallbacks.poster(
                              item.posterUrl,
                              label: item.title,
                            ),
                            title: item.title,
                            heroTag: uniqueTag,
                            year: item.year,
                            ratings: item.cardRatings,
                            itemUrl: item.url,
                            focusNode:
                                rIndex == 0 && widget.collections.isEmpty
                                ? widget.firstCardFocusNode
                                : null,
                            onTap: () {
                              final source = widget.source;
                              if (source != null) {
                                unawaited(source.open(context, item));
                                return;
                              }
                              DetailsRoute(
                                $extra: DetailsRouteExtra(item: item),
                              ).push<void>(context);
                            },
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildDebugTag(BuildContext context, WidgetRef ref) {
    bool isDebug = false;
    try {
      final manager = ref.read(extensionManagerProvider.notifier);
      final p = manager.getAllProviders().firstWhere(
        (p) => p.packageName == widget.providerId,
      );
      if (p.isDebug) {
        isDebug = true;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('SearchResultSection._buildDebugTag: $e');
    }

    if (!isDebug) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(left: 8.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.red,
          borderRadius: BorderRadius.circular(4),
        ),
        child: const Text(
          'DEBUG',
          style: TextStyle(
            fontSize: 10,
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}


class _CollectionBannerCard extends StatefulWidget {
  final HdrezkaCollection collection;
  final bool isLarge;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  const _CollectionBannerCard({
    required this.collection,
    required this.isLarge,
    this.focusNode,
    required this.onTap,
  });

  @override
  State<_CollectionBannerCard> createState() => _CollectionBannerCardState();
}

class _CollectionBannerCardState extends State<_CollectionBannerCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final thumbWidth = widget.isLarge ? 108.0 : 88.0;
    final cardWidth = widget.isLarge ? 420.0 : 300.0;

    return SizedBox(
      width: cardWidth,
      child: Material(
        color: _focused
            ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
            : theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: widget.focusNode,
          onFocusChange: (focused) {
            if (_focused != focused) setState(() => _focused = focused);
          },
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _focused
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outlineVariant.withValues(alpha: 0.35),
                width: _focused ? 2 : 1,
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: thumbWidth,
                  height: double.infinity,
                  child: widget.collection.coverUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: widget.collection.coverUrl,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => _fallbackThumb(theme),
                        )
                      : _fallbackThumb(theme),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.collection.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: widget.isLarge ? 14 : 13,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Icon(
                              Icons.collections_bookmark_rounded,
                              size: 13,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                widget.collection.count > 0
                                    ? 'HDRezka · ${widget.collection.count}'
                                    : 'HDRezka Collection',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: _focused
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _fallbackThumb(ThemeData theme) => Container(
    color: theme.colorScheme.surfaceContainerHighest,
    alignment: Alignment.center,
    child: Icon(
      Icons.collections_bookmark_rounded,
      color: theme.colorScheme.primary,
      size: 24,
    ),
  );
}
