import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/hdrezka_collections_service.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/loading_indicator.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../../shared/widgets/shimmer_placeholder.dart';
import 'search_provider.dart';

/// Full-screen paginated browser for a curated HDRezka collection.
class HdrezkaCollectionScreen extends ConsumerStatefulWidget {
  final HdrezkaCollection collection;

  const HdrezkaCollectionScreen({super.key, required this.collection});

  @override
  ConsumerState<HdrezkaCollectionScreen> createState() =>
      _HdrezkaCollectionScreenState();
}

class _HdrezkaCollectionScreenState
    extends ConsumerState<HdrezkaCollectionScreen> {
  final ScrollController _scrollController = ScrollController();
  final List<MultimediaItem> _items = [];
  CancelToken? _cancelToken;

  int _page = 0;
  bool _hasMore = true;
  bool _isLoading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_loadNextPage());
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 300) {
      unawaited(_loadNextPage());
    }
  }

  Future<void> _loadNextPage() async {
    if (_isLoading || !_hasMore) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });

    final nextPage = _page + 1;
    final token = CancelToken();
    _cancelToken = token;

    try {
      final service = ref.read(hdrezkaCollectionsServiceProvider);
      final result = await service.fetchCollectionItems(
        widget.collection,
        page: nextPage,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _items.addAll(result.items);
        _page = result.page;
        _hasMore = result.hasMore && result.items.isNotEmpty;
        _isLoading = false;
      });
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted) return;
      setState(() {
        _error = e.message ?? 'Failed to load collection';
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isLarge = context.isTabletOrLarger;
    final maxExtent = isLarge ? 220.0 : 150.0;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final crossAxisCount = (screenWidth / maxExtent).ceil().clamp(2, 8);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Flexible(
              child: Text(
                widget.collection.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            if (widget.collection.count > 0) ...[
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${widget.collection.count}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
            ],
          ],
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        elevation: 0,
      ),
      body: _buildBody(context, maxExtent, crossAxisCount),
    );
  }

  Widget _buildBody(
    BuildContext context,
    double maxExtent,
    int crossAxisCount,
  ) {
    if (_items.isEmpty && _isLoading) {
      return const Center(child: AppLoadingIndicator());
    }

    if (_items.isEmpty && _error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: _loadNextPage,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    if (_items.isEmpty) {
      return Center(
        child: Text(
          'No titles found in this collection',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    final shimmerCount = _isLoading ? crossAxisCount : 0;

    return GridView.builder(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: maxExtent,
        childAspectRatio: 0.56,
        crossAxisSpacing: 16,
        mainAxisSpacing: 16,
      ),
      itemCount: _items.length + shimmerCount,
      itemBuilder: (context, index) {
        if (index >= _items.length) {
          return ShimmerPlaceholder(borderRadius: 12);
        }

        final item = _items[index];
        // Trigger next page proactively when TV D-pad nears the bottom rows.
        if (index >= _items.length - crossAxisCount &&
            _hasMore &&
            !_isLoading) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_loadNextPage());
          });
        }

        return MultimediaCard(
          imageUrl: item.posterUrl,
          title: item.title,
          heroTag: 'hdrezka_col_${widget.collection.id}_${item.url}_$index',
          isPortrait: true,
          year: item.year,
          ratings: item.cardRatings,
          itemUrl: item.url,
          onTap: () {
            unawaited(
              DetailsRoute(
                $extra: DetailsRouteExtra(item: item),
              ).push<void>(context),
            );
          },
        );
      },
    );
  }
}