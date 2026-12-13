import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/actor_details_service.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/cards_wrapper.dart';
import '../../../shared/widgets/tv_top_scroll_guard.dart';
import '../../../shared/widgets/multimedia_card.dart';

/// Displays an actor/director profile (photo, biographical facts, short
/// biography) and their filmography with career filter chips.
class ActorDetailsScreen extends ConsumerStatefulWidget {
  final ActorDetailsRequest request;

  const ActorDetailsScreen({super.key, required this.request});

  static Future<void> open(
    BuildContext context, {
    required ActorDetailsRequest request,
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ActorDetailsScreen(request: request),
      ),
    );
  }

  @override
  ConsumerState<ActorDetailsScreen> createState() => _ActorDetailsScreenState();
}

class _ActorDetailsScreenState extends ConsumerState<ActorDetailsScreen> {
  /// `null` means "Все" (all unique credits combined).
  String? _selectedCareer;
  bool _bioExpanded = false;

  void _openItem(BuildContext context, MultimediaItem item, bool isTmdbSource) {
    if (isTmdbSource && item.tmdbId != null) {
      final mediaType = item.contentType == MultimediaContentType.series
          ? 'tv'
          : 'movie';
      TmdbDetailsRoute(
        movieId: item.tmdbId!,
        mediaType: mediaType,
        heroTag: 'actor_${item.tmdbId}_${item.title}',
        placeholderPoster: item.posterUrl,
      ).push<void>(context);
      return;
    }

    DetailsRoute($extra: DetailsRouteExtra(item: item)).push<void>(context);
  }

  @override
  Widget build(BuildContext context) {
    final asyncProfile = ref.watch(actorDetailsProvider(widget.request));
    final theme = Theme.of(context);
    final isDesktop = context.isDesktop;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          asyncProfile.asData?.value.name ?? widget.request.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: asyncProfile.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.person_off_rounded,
                  size: 48,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 12),
                Text(
                  'Не удалось загрузить страницу актёра',
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () =>
                      ref.invalidate(actorDetailsProvider(widget.request)),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Повторить'),
                ),
              ],
            ),
          ),
        ),
        data: (profile) => _buildContent(context, profile, isDesktop),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    ActorProfile profile,
    bool isDesktop,
  ) {
    final theme = Theme.of(context);
    final horizontalPad = isDesktop ? 36.0 : 16.0;

    final selectedSection = _selectedCareer == null
        ? null
        : profile.careers.cast<ActorCareerSection?>().firstWhere(
            (s) => s?.title == _selectedCareer,
            orElse: () => null,
          );
    final displayedItems =
        selectedSection?.items ?? profile.allUniqueItems;

    return TvTopScrollGuard(
      builder: (context, scrollController) => CustomScrollView(
        controller: scrollController,
        slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPad,
              12,
              horizontalPad,
              20,
            ),
            child: _buildBioHeader(context, profile, isDesktop),
          ),
        ),
        if (profile.careers.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPad,
                0,
                horizontalPad,
                16,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Фильмография (${displayedItems.length})',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (profile.careers.length > 1) ...[
                    const SizedBox(height: 12),
                    _buildCareerChips(context, profile),
                  ],
                ],
              ),
            ),
          ),
        if (displayedItems.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPad,
                vertical: 32,
              ),
              child: Text(
                'Фильмы не найдены',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              horizontalPad,
              4,
              horizontalPad,
              48,
            ),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: isDesktop ? 210 : 150,
                childAspectRatio: isDesktop ? 0.57 : 0.56,
                crossAxisSpacing: isDesktop ? 20 : 12,
                mainAxisSpacing: isDesktop ? 24 : 16,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final item = displayedItems[index];
                return MultimediaCard(
                  imageUrl: item.posterUrl,
                  title: item.title,
                  year: item.year,
                  ratings: item.cardRatings,
                  itemUrl: item.url,
                  heroTag:
                      'actor_${widget.request.cacheKey}_${item.url}_$index',
                  onTap: () =>
                      _openItem(context, item, profile.isTmdbSource),
                );
              }, childCount: displayedItems.length),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBioHeader(
    BuildContext context,
    ActorProfile profile,
    bool isDesktop,
  ) {
    final theme = Theme.of(context);
    final photoWidth = isDesktop ? 156.0 : 110.0;
    final photoHeight = isDesktop ? 220.0 : 156.0;

    final photoWidget = ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: photoWidth,
        height: photoHeight,
        color: theme.colorScheme.surfaceContainerHighest,
        child: profile.photoUrl != null && profile.photoUrl!.isNotEmpty
            ? CachedNetworkImage(
                imageUrl: profile.photoUrl!,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => Center(
                  child: Icon(
                    Icons.person_rounded,
                    size: isDesktop ? 56 : 40,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            : Center(
                child: Icon(
                  Icons.person_rounded,
                  size: isDesktop ? 56 : 40,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
      ),
    );

    final facts = <(String, String)>[
      if (profile.career != null && profile.career!.isNotEmpty)
        ('Карьера', profile.career!),
      if (profile.birthDate != null && profile.birthDate!.isNotEmpty)
        ('Дата рождения', profile.birthDate!),
      if (profile.birthPlace != null && profile.birthPlace!.isNotEmpty)
        ('Место рождения', profile.birthPlace!),
      if (profile.deathDate != null && profile.deathDate!.isNotEmpty)
        ('Дата смерти', profile.deathDate!),
      if (profile.deathPlace != null && profile.deathPlace!.isNotEmpty)
        ('Место смерти', profile.deathPlace!),
      if (profile.height != null && profile.height!.isNotEmpty)
        ('Рост', profile.height!),
    ];

    final bio = profile.biography?.trim();
    final hasLongBio = bio != null && bio.length > 260;

    return Container(
      padding: EdgeInsets.all(isDesktop ? 22 : 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              photoWidget,
              SizedBox(width: isDesktop ? 24 : 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      style: (isDesktop
                              ? theme.textTheme.headlineSmall
                              : theme.textTheme.titleLarge)
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    if (profile.originalName != null &&
                        profile.originalName!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        profile.originalName!,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (facts.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      for (final (label, value) in facts)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: RichText(
                            text: TextSpan(
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontSize: isDesktop ? 15 : 13,
                                height: 1.3,
                              ),
                              children: [
                                TextSpan(
                                  text: '$label: ',
                                  style: TextStyle(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                TextSpan(
                                  text: value,
                                  style: TextStyle(
                                    color: theme.colorScheme.onSurface,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (bio != null && bio.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'Биография',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              bio,
              maxLines: _bioExpanded ? null : 4,
              overflow:
                  _bioExpanded ? TextOverflow.visible : TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: isDesktop ? 15 : 13.5,
                height: 1.45,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.9),
              ),
            ),
            if (hasLongBio) ...[
              const SizedBox(height: 8),
              CardsWrapper(
                onTap: () => setState(() => _bioExpanded = !_bioExpanded),
                borderRadius: BorderRadius.circular(8),
                scaleFactor: 1.03,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Text(
                    _bioExpanded ? 'Свернуть' : 'Читать полностью',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildCareerChips(BuildContext context, ActorProfile profile) {
    final theme = Theme.of(context);
    final total = profile.totalCredits;

    Widget buildChip({
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return CardsWrapper(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        scaleFactor: 1.04,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.primary
                : theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: selected
                  ? theme.colorScheme.onPrimary
                  : theme.colorScheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        buildChip(
          label: 'Все ($total)',
          selected: _selectedCareer == null,
          onTap: () => setState(() => _selectedCareer = null),
        ),
        for (final section in profile.careers)
          buildChip(
            label: '${section.title} (${section.items.length})',
            selected: _selectedCareer == section.title,
            onTap: () => setState(() => _selectedCareer = section.title),
          ),
      ],
    );
  }
}
