import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/responsive_util.dart';
import '../core/theme_controller.dart';
import '../services/alexa_link_service.dart';
import '../services/google_link_service.dart';
import '../services/efactor_cloud_service.dart';
import '../services/json_http.dart';
import '../sdui/schema_guard.dart';
import '../sdui/schema_pull_to_refresh.dart';
import '../sdui/schema_runtime.dart';
import '../sdui/sdui_network_image_cache.dart';
import 'iot_schema_icon.dart';
import 'iot_sdui_state.dart';

class IotSduiRenderer {
  IotSduiRenderer(this.state) : _icons = IotSchemaIcon(state.schema);

  static final Map<String, int> _lastToggleTapAt = <String, int>{};
  static final Set<String> _togglesInFlight = <String>{};

  @visibleForTesting
  static void resetToggleThrottleForTesting() {
    _lastToggleTapAt.clear();
    _togglesInFlight.clear();
  }

  final IotSduiState state;
  final IotSchemaIcon _icons;

  Widget build(BuildContext context) {
    final theme = state.theme;
    final background =
        _cssColor(theme['background']) ?? Theme.of(context).colorScheme.surface;

    // This renderer is mounted directly inside the page SafeArea. Use this
    // root viewport to select the schema breakpoint before applying page
    // padding/max-content-width. Nested component widths are only used later
    // for actual layout math, never for breakpoint selection.
    return LayoutBuilder(
      builder: (context, constraints) {
        final mediaSize = MediaQuery.sizeOf(context);
        final viewportWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : mediaSize.width;
        final viewportHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : mediaSize.height;
        final orientation =
            viewportWidth > viewportHeight ? 'landscape' : 'portrait';
        final schemaRuntime = SchemaRuntime(state.schema);

        final basePage = Map<String, dynamic>.from(state.page);
        final page = schemaRuntime.resolveResponsiveMap(
          basePage,
          viewportWidth,
          logicalHeight: viewportHeight,
          orientation: orientation,
        );

        final baseLayout =
            _map(state.schema['layout']) ?? const <String, dynamic>{};
        final layout = schemaRuntime.resolveResponsiveMap(
          baseLayout,
          viewportWidth,
          logicalHeight: viewportHeight,
          orientation: orientation,
        );

        final pagePadding = _pagePadding(page, layout: layout);
        final maxContentWidth = _number(
          page['maxContentWidth'] ??
              page['maximumContentWidth'] ??
              layout['maxContentWidth'] ??
              layout['maximumContentWidth'],
        );

        // Fix 5: keep the raw component maps here and defer the (non-trivial)
        // responsive resolution into the lazy list builder below, so we only
        // resolve the components actually being built for the viewport instead
        // of every component on every page build.
        final components = <Map<String, dynamic>>[
          for (final raw in state.components)
            if (_map(raw) case final component?) component,
        ];

        Widget content = SchemaPullToRefresh(
          onRefresh: _refresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: <Widget>[
              if (state.isShowingCachedData)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    pagePadding.left,
                    pagePadding.top > 0 ? pagePadding.top / 2 : 8,
                    pagePadding.right,
                    8,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .errorContainer
                            .withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: Theme.of(context)
                              .colorScheme
                              .error
                              .withValues(alpha: 0.4),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.cloud_off_outlined,
                            size: 16,
                            color: Theme.of(context).colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              state.lastWarning ??
                                  'Showing saved offline data (server unavailable)',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).colorScheme.error,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  pagePadding.left,
                  pagePadding.top,
                  pagePadding.right,
                  0,
                ),
                sliver: SliverToBoxAdapter(child: _buildHeader(context, page)),
              ),
              // Lazy component list (Fix 1): a SliverList only builds and lays
              // out the components currently in/near the viewport, instead of
              // the previous SliverToBoxAdapter-per-component which built every
              // card eagerly on every frame. Each card is wrapped in a
              // RepaintBoundary (Fix 2) so a live-value update repaints only the
              // card that changed, not the whole scroll layer. Horizontal page
              // padding is applied once to the whole list via SliverPadding.
              // Lazy component slivers: runs of ordinary components stay in a
              // lazy SliverList, while each deviceGrid becomes its own lazy
              // SliverList-of-rows so only on-screen device cards are built.
              // Previously the whole grid built every card in one frame, which
              // froze the page on open for device-heavy accounts.
              ..._buildComponentSlivers(
                context,
                components,
                schemaRuntime,
                viewportWidth: viewportWidth,
                viewportHeight: viewportHeight,
                orientation: orientation,
                pagePadding: pagePadding,
              ),
              if (state.lastError != null)
                SliverPadding(
                  padding: EdgeInsets.only(
                    left: pagePadding.left,
                    right: pagePadding.right,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _runtimeError(context, state.lastError!),
                  ),
                ),
              SliverToBoxAdapter(child: SizedBox(height: pagePadding.bottom)),
            ],
          ),
        );

        if (maxContentWidth != null &&
            maxContentWidth > 0 &&
            maxContentWidth.isFinite) {
          content = Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxContentWidth),
              child: content,
            ),
          );
        }

        return ColoredBox(color: background, child: content);
      },
    );
  }

  Future<void> _refresh() async {
    // Pull-to-refresh must fetch live IoT schema (reloadHandler uses
    // forceRefresh: true), then refresh the device grid datasource.
    final reload = state.reloadHandler;
    if (reload != null) {
      await reload();
    } else {
      await state.refreshDeviceGrid();
      return;
    }
    if (state.deviceGrid != null) {
      await state.refreshDeviceGrid();
    }
  }

  Widget _buildHeader(BuildContext context, Map<String, dynamic> page) {
    final header = _map(page['header']);

    if (header == null) {
      logDebug(
        '[IOT_SDUI][CAPABILITY] page.header not declared; '
        'rendering page without a header. '
        'pageKeys=${state.page.keys.join(",")}',
      );
      return const SizedBox.shrink();
    }

    return _buildHeaderFor(context, header, screen: page);
  }

  /// The My Devices header, reusable by other IoT screens (the dual page).
  /// [screen] is the `screen.*` binding for action `showWhen` conditions.
  /// [back] is placed first on the left; [backAlign] (schema
  /// `topBar.backAlign`: top / center / bottom) aligns the header row.
  Widget _buildHeaderFor(
    BuildContext context,
    Map<String, dynamic> header, {
    Map<String, dynamic>? screen,
    Widget? back,
    String? backAlign,
  }) {
    return state.withScreen(
      screen,
      () => _buildHeaderBody(
        context,
        header,
        back: back,
        backAlign: backAlign,
      ),
    );
  }

  Widget _buildHeaderBody(
    BuildContext context,
    Map<String, dynamic> header, {
    Widget? back,
    String? backAlign,
  }) {
    final style = _map(header['style']) ?? const <String, dynamic>{};
    final padding = _edgeInsets(style['padding']) ?? EdgeInsets.zero;
    final gap = _number(style['gap']) ?? 0.0;

    // Schema `showWhen` on a header action (e.g. the add action's
    // {{screen.id != "dualDevices"}}). Actions without it are unchanged.
    final orderedActions = _collectHeaderActions(header)
        .where((action) =>
            !action.containsKey('showWhen') ||
            state.resolveCondition(action['showWhen'], fallback: true))
        .toList();
    final leading = <Widget>[if (back != null) back];
    final trailing = <Widget>[];

    final voiceShortcut = _findHeaderVoiceAssistantShortcut();
    if (voiceShortcut != null) {
      trailing.add(
        _buildVoiceAssistantHeaderTrigger(context, voiceShortcut, header),
      );
    }

    for (final action in orderedActions) {
      final isAvatar = action['_isAvatar'] == true;
      final widget = isAvatar
          ? _buildHeaderAvatar(context, action, header)
          : _buildHeaderAction(context, action, header);
      final placement = _map(action['placement']);
      final align = placement?['align']?.toString().toLowerCase();
      if (align == 'left') {
        leading.add(widget);
      } else {
        trailing.add(widget);
      }
    }

    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: switch (backAlign?.trim().toLowerCase()) {
              'top' || 'start' => CrossAxisAlignment.start,
              'bottom' || 'end' => CrossAxisAlignment.end,
              _ => CrossAxisAlignment.center,
            },
            children: <Widget>[
              if (leading.isNotEmpty) ...[
                Wrap(spacing: gap, runSpacing: gap, children: leading),
                SizedBox(width: gap > 0 ? gap : 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (header['eyebrow']?.toString().isNotEmpty == true)
                      Text(
                        header['eyebrow'].toString(),
                        style:
                            _textStyle(context, inline: _map(style['eyebrow'])),
                      ),
                    if (header['title']?.toString().isNotEmpty == true)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          header['title'].toString(),
                          maxLines: 1,
                          style: _textStyle(
                            context,
                            inline:
                                _darkSafeInline(context, _map(style['title'])),
                          ),
                        ),
                      ),
                    if (_headerSubtitle(header).isNotEmpty)
                      Text(
                        _headerSubtitle(header),
                        style: _textStyle(context,
                            inline: _map(style['subtitle'])),
                      ),
                  ],
                ),
              ),
              if (trailing.isNotEmpty)
                Wrap(spacing: gap, runSpacing: gap, children: trailing),
            ],
          ),
          if (state.isSearchVisible) ...[
            const SizedBox(height: 12),
            _buildSearchBar(context, header),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchBar(BuildContext context, Map<String, dynamic> header) {
    final searchConfig = _map(header['search']) ?? const <String, dynamic>{};
    return _IotSearchBarWidget(
      state: state,
      searchConfig: searchConfig,
      icons: _icons,
    );
  }

  Widget _buildEmptySearchState(BuildContext context, String query) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: _icons.buildNamed(
                  context,
                  name: 'search',
                  width: 26,
                  height: 26,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'No devices found',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'No devices match "$query"',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            TextButton.icon(
              onPressed: () => state.clearSearchQuery(),
              icon: const Icon(Icons.clear, size: 16),
              label: const Text('Clear search'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyGridState(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Icon(
                  Icons.devices_outlined,
                  size: 28,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'No devices found',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'No connected IoT devices are currently available for this account.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            TextButton.icon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Refresh devices'),
            ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _collectHeaderActions(
    Map<String, dynamic> header,
  ) {
    final collected = <Map<String, dynamic>>[];
    final seenIds = <String>{};

    void addCandidate(Map<String, dynamic>? candidate, {String? defaultId}) {
      if (candidate == null) return;
      final id = candidate['id']?.toString().trim() ?? defaultId ?? '';
      if (id.isNotEmpty && seenIds.contains(id)) return;
      if (id.isNotEmpty) seenIds.add(id);

      collected.add(Map<String, dynamic>.from(candidate));
    }

    // 1. Explicit actions array
    final actions = header['actions'];
    if (actions is List) {
      for (final raw in actions) {
        addCandidate(_map(raw));
      }
    }

    // 2. Primary action
    addCandidate(_map(header['action']));

    // 3. Dynamically scan all other sub-objects for button/action definitions
    // (e.g. search.button, filter.button, notifications.button, settings.button)
    for (final entry in header.entries) {
      final key = entry.key;
      if (key == 'style' ||
          key == 'eyebrow' ||
          key == 'title' ||
          key == 'subtitle' ||
          key == 'subtitleBind' ||
          key == 'actions' ||
          key == 'action' ||
          key == 'avatar') {
        continue;
      }
      final val = _map(entry.value);
      if (val == null) continue;
      if (val['enabled'] == false) continue;

      final btn = _map(val['button']) ?? _map(val['action']);
      if (btn != null) {
        addCandidate(btn, defaultId: key);
      } else if (val['type'] == 'iconButton' ||
          val['type'] == 'actionButton' ||
          val['onTap'] != null) {
        addCandidate(val, defaultId: key);
      }
    }

    // 4. Avatar (if not replaced by another action with placement.replacesAvatar)
    final avatar = _map(header['avatar']);
    final avatarAction = _map(avatar?['onTap']) ?? _map(avatar?['action']);
    final hasReplacesAvatar = collected.any(
      (a) => _map(a['placement'])?['replacesAvatar'] == true,
    );

    if (avatar != null && !hasReplacesAvatar) {
      final avatarId = avatar['id']?.toString().trim() ??
          avatarAction?['id']?.toString().trim() ??
          'headerAvatar';
      if (!seenIds.contains(avatarId)) {
        seenIds.add(avatarId);
        final avatarMap = Map<String, dynamic>.from(avatar);
        avatarMap['id'] = avatarId;
        avatarMap['_isAvatar'] = true;
        collected.add(avatarMap);
      }
    }

    return _orderHeaderActions(collected);
  }

  List<Map<String, dynamic>> _orderHeaderActions(
    List<Map<String, dynamic>> actions,
  ) {
    if (actions.length <= 1) return actions;

    final result = <Map<String, dynamic>>[];
    final pendingBefore = <String, List<Map<String, dynamic>>>{};
    final pendingAfter = <String, List<Map<String, dynamic>>>{};

    for (final action in actions) {
      final placement = _map(action['placement']);
      final beforeId = placement?['before']?.toString().trim();
      final afterId = placement?['after']?.toString().trim();

      if (beforeId != null && beforeId.isNotEmpty) {
        pendingBefore.putIfAbsent(beforeId, () => []).add(action);
      } else if (afterId != null && afterId.isNotEmpty) {
        pendingAfter.putIfAbsent(afterId, () => []).add(action);
      } else {
        result.add(action);
      }
    }

    var modified = true;
    var iterations = 0;
    while (modified && iterations < 10) {
      modified = false;
      iterations++;

      final beforeKeys = List<String>.from(pendingBefore.keys);
      for (final targetId in beforeKeys) {
        final idx = result.indexWhere((a) => a['id']?.toString() == targetId);
        if (idx != -1) {
          final items = pendingBefore.remove(targetId)!;
          result.insertAll(idx, items);
          modified = true;
        }
      }

      final afterKeys = List<String>.from(pendingAfter.keys);
      for (final targetId in afterKeys) {
        final idx = result.indexWhere((a) => a['id']?.toString() == targetId);
        if (idx != -1) {
          final items = pendingAfter.remove(targetId)!;
          result.insertAll(idx + 1, items);
          modified = true;
        }
      }
    }

    for (final items in pendingBefore.values) {
      result.addAll(items);
    }
    for (final items in pendingAfter.values) {
      result.addAll(items);
    }

    return result;
  }

  String _headerSubtitle(Map<String, dynamic> header) {
    final binding = _map(header['subtitleBind']);
    final template = binding?['template']?.toString();
    if (template == null || template.trim().isEmpty) {
      return header['subtitle']?.toString() ?? '';
    }

    return template.replaceAllMapped(RegExp(r'\{\{([^}]+)\}\}'), (match) {
      final path = match.group(1)?.trim() ?? '';
      final value = state.readBinding(path);
      return value?.toString() ?? '';
    });
  }

  Widget _buildHeaderAvatar(
    BuildContext context,
    Map<String, dynamic> avatar,
    Map<String, dynamic> header,
  ) {
    final headerStyle = _map(header['style']) ?? const <String, dynamic>{};

    final size = _number(headerStyle['avatarSize']);
    final radius = _number(headerStyle['avatarRadius']);
    final iconSize = _number(headerStyle['avatarIconSize']);
    if (size == null || radius == null || iconSize == null) {
      return _schemaError(
        context,
        'page.header.style.avatarSize/avatarRadius/avatarIconSize',
      );
    }

    final iconName = avatar['icon']?.toString();
    final color =
        _cssColor(avatar['color']) ?? Theme.of(context).colorScheme.onPrimary;
    final action = _map(avatar['onTap']) ?? _map(avatar['action']);

    final box = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _cssColor(avatar['background']),
        gradient: _gradient(avatar['background']?.toString()),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Center(
        child: iconName == null
            ? const SizedBox.shrink()
            : _icons.buildNamed(
                context,
                name: iconName,
                width: iconSize,
                height: iconSize,
                color: color,
              ),
      ),
    );

    if (action == null || !state.canExecuteAction(action)) return box;

    return InkWell(
      borderRadius: BorderRadius.circular(radius),
      onTap: () => state.executeAction(action),
      child: box,
    );
  }

  Widget _buildHeaderAction(
    BuildContext context,
    Map<String, dynamic> action,
    Map<String, dynamic> header,
  ) {
    final iconName = action['icon']?.toString() ??
        action['control']?.toString() ??
        action['id']?.toString();
    if (iconName == null || iconName.isEmpty) {
      return _schemaError(context, 'page.header.action/icon');
    }

    final style = _map(action['style']) ?? const <String, dynamic>{};
    final headerStyle = _map(header['style']) ?? const <String, dynamic>{};
    final tapAction = _map(action['onTap']) ??
        (state.canExecuteAction(action) ? action : null);

    final actionId = action['id']?.toString() ?? '';
    final isSearchButton = actionId == 'searchDevices' || iconName == 'search';
    final isActive = isSearchButton && state.isSearchVisible;

    final defaultIconColor = isActive
        ? (_cssColor(state.theme['accent']) ??
            Theme.of(context).colorScheme.primary)
        : Theme.of(context).colorScheme.onSurface;

    final iconColor = _cssColor(style['color']) ??
        _cssColor(action['color']) ??
        defaultIconColor;

    final iconSize = _number(style['iconSize']) ??
        _number(headerStyle['avatarIconSize']) ??
        22.0;

    final Widget icon = _icons.buildNamed(
      context,
      name: iconName,
      width: iconSize,
      height: iconSize,
      color: iconColor,
    );

    final defaultSize = _number(headerStyle['avatarSize']) ?? 42.0;
    final defaultRadius = _number(headerStyle['avatarRadius']) ?? 14.0;
    final width = _number(style['width']) ?? defaultSize;
    final height = _number(style['height']) ?? defaultSize;
    final radius = _number(style['borderRadius']) ?? defaultRadius;
    final background = style['background']?.toString();

    Color? fallbackBg;
    BoxBorder? fallbackBorder;
    if (background == null) {
      if (isActive) {
        final accent = _cssColor(state.theme['accent']) ??
            Theme.of(context).colorScheme.primary;
        fallbackBg = accent.withValues(alpha: 0.12);
        fallbackBorder = Border.all(
          color: accent.withValues(alpha: 0.4),
          width: 1.2,
        );
      } else {
        fallbackBg = Theme.of(context)
            .colorScheme
            .surfaceContainerHighest
            .withValues(alpha: 0.4);
        fallbackBorder = Border.all(
          color: Colors.grey.withValues(alpha: 0.18),
          width: 1.0,
        );
      }
    }

    final visual = Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _cssColor(background) ?? fallbackBg,
        gradient: _gradient(background),
        borderRadius: BorderRadius.circular(radius),
        border: fallbackBorder,
        boxShadow: _boxShadowList(style['boxShadow']),
      ),
      child: icon,
    );

    final enabled = tapAction != null && state.canExecuteAction(tapAction);
    if (!enabled) return visual;

    return Semantics(
      button: true,
      label: action['ariaLabel']?.toString() ??
          action['label']?.toString() ??
          action['title']?.toString(),
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: () => state.executeAction(tapAction),
        child: visual,
      ),
    );
  }

  Widget _buildComponent(BuildContext context, Map<String, dynamic> component) {
    switch (component['type']?.toString()) {
      case 'summaryCard':
        return _buildSummaryCard(context, component);
      case 'deviceGrid':
        return _buildDeviceGrid(context, component);
      case 'integrationShortcuts':
        return _buildIntegrationShortcuts(context, component);
      default:
        // Tolerant forward-compat: skip unknown component types so additive
        // schema changes never hard-break the dashboard.
        assert(() {
          debugPrint(
            '[IoT] skipping unsupported component type: ${component['type']}',
          );
          return true;
        }());
        return const SizedBox.shrink();
    }
  }

  /// Backend-added IoT dashboard component:
  /// - When `displayMode == "voiceAssistantSheet"`, renders via a single header
  ///   trigger button (next to search/add) that opens a bottom sheet.
  /// - Otherwise keeps rendering the legacy 2-card shortcut row.
  Widget _buildIntegrationShortcuts(
    BuildContext context,
    Map<String, dynamic> component,
  ) {
    if (_isVoiceAssistantSheet(component) &&
        _map(component['trigger']) != null) {
      return const SizedBox.shrink();
    }

    final items = component['items'];
    if (items is! List || items.isEmpty) {
      return const SchemaIssueWidget(
        title: 'IoT integrationShortcuts: no data to render',
        componentType: 'integrationShortcuts',
        details: [
          'The schema did not send an "items" array (or it was empty).',
          'Expected: components[] → integrationShortcuts → "items": [ { id, label, icon, onTap }, … ].',
          'Each item needs at least a "label" and an "icon" that exists in the schema "icons" map.',
        ],
      );
    }

    final style = _map(component['style']) ?? const <String, dynamic>{};
    final layout = _map(component['layout']) ?? const <String, dynamic>{};
    final itemStyle = _map(component['itemStyle']) ?? const <String, dynamic>{};
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final columns = _int(layout['columns']) ?? 2;
    final gap = _number(layout['gap']) ?? _number(style['gap']) ?? 12.0;
    final marginBottom = _number(style['marginBottom']) ?? 0.0;

    final padding = _edgeInsets(itemStyle['padding']) ??
        const EdgeInsets.symmetric(horizontal: 14, vertical: 13);
    final radius = _number(itemStyle['borderRadius']) ?? 22.0;
    final iconSize = _number(itemStyle['iconSize']) ?? 30.0;
    final innerGap = _number(itemStyle['gap']) ?? 10.0;
    final labelFont = _map(itemStyle['labelFont']) ?? const <String, dynamic>{};
    final labelSize = _number(labelFont['fontSize']) ?? 15.0;
    final labelWeight = _fontWeight(labelFont['fontWeight']) ?? FontWeight.w800;
    final chevronColor =
        _cssColor(itemStyle['chevronColor']) ?? const Color(0xFF9CA3AF);
    final shadow = _boxShadowList(itemStyle['shadow']);

    final cards = <Widget>[];
    for (final raw in items) {
      final item = _map(raw);
      if (item == null) continue;

      final bg = _cssColor(
            isDark ? item['backgroundDark'] : item['background'],
          ) ??
          _cssColor(item['background']);
      final labelColor = _cssColor(
            isDark ? item['labelColorDark'] : item['labelColor'],
          ) ??
          Theme.of(context).colorScheme.onSurface;
      final iconName = item['icon']?.toString().trim() ?? '';
      final label = item['label']?.toString() ?? '';
      final showChevron = item['chevron'] == true;

      // onTap: openUrl → open externally; empty url is a no-op (backend
      // populates the real URLs server-side later, no app change needed).
      final onTap = _map(item['onTap']);
      final url = (onTap?['url'] ?? item['url'])?.toString().trim() ?? '';

      Widget card = Container(
        padding: padding,
        decoration: BoxDecoration(
          // No color filter on the icon → brand logos keep their colors.
          color: bg,
          borderRadius: BorderRadius.circular(radius),
          boxShadow: shadow,
        ),
        child: Row(
          children: [
            if (iconName.isNotEmpty)
              _icons.buildNamed(
                context,
                name: iconName,
                width: iconSize,
                height: iconSize,
              ),
            if (iconName.isNotEmpty) SizedBox(width: innerGap),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: labelSize,
                  fontWeight: labelWeight,
                  color: labelColor,
                ),
              ),
            ),
            if (showChevron)
              Icon(Icons.chevron_right, color: chevronColor, size: 20),
          ],
        ),
      );

      if (url.isNotEmpty) {
        card = Semantics(
          button: true,
          label: item['ariaLabel']?.toString() ?? label,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(radius),
              onTap: () => _openExternalUrl(url),
              child: card,
            ),
          ),
        );
      }

      cards.add(card);
    }

    if (cards.isEmpty) {
      return const SchemaIssueWidget(
        title: 'IoT integrationShortcuts: items had no valid entries',
        componentType: 'integrationShortcuts',
        details: [
          'The "items" array was present but none of its entries were objects.',
          'Each entry must be a JSON object, e.g. { "id": "alexa", "label": "Alexa", "icon": "alexaBrand" }.',
        ],
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: marginBottom),
      child: GridView.count(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisCount: columns < 1 ? 1 : columns,
        mainAxisSpacing: gap,
        crossAxisSpacing: gap,
        childAspectRatio: 3.2,
        children: cards,
      ),
    );
  }

  bool _isVoiceAssistantSheet(Map<String, dynamic> component) {
    return component['type']?.toString() == 'integrationShortcuts' &&
        component['displayMode']?.toString().trim() == 'voiceAssistantSheet';
  }

  Map<String, dynamic>? _findHeaderVoiceAssistantShortcut() {
    for (final raw in state.components) {
      final component = _map(raw);
      if (component == null || !_isVoiceAssistantSheet(component)) continue;
      final trigger = _map(component['trigger']);
      if (trigger == null) continue;
      final placement = trigger['placement']?.toString().trim().toLowerCase();
      if (placement == null || placement.isEmpty || placement == 'header') {
        return component;
      }
    }
    return null;
  }

  Widget _buildSchemaIconWidget(
    BuildContext context,
    dynamic rawIcon, {
    required double size,
    Color? color,
    IconData fallbackIcon = Icons.graphic_eq,
  }) {
    final iconMap = _map(rawIcon);
    if (iconMap != null) {
      return _icons.buildDefinition(
        context,
        definition: iconMap,
        width: size,
        height: size,
        color: color,
      );
    }
    final iconName = rawIcon?.toString().trim() ?? '';
    if (iconName.isNotEmpty) {
      return _icons.buildNamed(
        context,
        name: iconName,
        width: size,
        height: size,
        color: color,
      );
    }
    return Icon(fallbackIcon, size: size, color: color);
  }

  Widget _buildVoiceAssistantHeaderTrigger(
    BuildContext context,
    Map<String, dynamic> component,
    Map<String, dynamic> header,
  ) {
    final trigger = _map(component['trigger']) ?? const <String, dynamic>{};
    final style = _map(trigger['style']) ?? const <String, dynamic>{};
    final headerStyle = _map(header['style']) ?? const <String, dynamic>{};
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final defaultSize = _number(headerStyle['avatarSize']) ?? 42.0;
    final defaultRadius = _number(headerStyle['avatarRadius']) ?? 14.0;
    final size = _number(style['size']) ?? defaultSize;
    final width = _number(style['width']) ?? size;
    final height = _number(style['height']) ?? size;
    final radius = _number(style['borderRadius']) ?? defaultRadius;
    final iconSize = _number(style['iconSize']) ??
        _number(headerStyle['avatarIconSize']) ??
        22.0;

    final backgroundRaw = isDark
        ? (style['backgroundDark'] ?? style['background'])
        : (style['background'] ?? style['backgroundDark']);
    final bgColor = _cssColor(backgroundRaw) ??
        Theme.of(
          context,
        ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.4);
    final iconColor = _cssColor(
          isDark
              ? (style['colorDark'] ?? style['color'])
              : (style['color'] ?? style['colorDark']),
        ) ??
        Theme.of(context).colorScheme.onSurface;

    final label = trigger['ariaLabel']?.toString().trim() ??
        trigger['title']?.toString().trim() ??
        'Voice assistants';
    final tooltipText = trigger['title']?.toString().trim() ?? label;

    final visual = Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bgColor,
        gradient: _gradient(backgroundRaw),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: Colors.grey.withValues(alpha: isDark ? 0.18 : 0.14),
          width: 1.0,
        ),
        boxShadow: _boxShadowList(style['boxShadow']),
      ),
      child: _buildSchemaIconWidget(
        context,
        trigger['icon'],
        size: iconSize,
        color: iconColor,
      ),
    );

    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: tooltipText,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(radius),
            onTap: () => _showVoiceAssistantSheet(context, component),
            child: visual,
          ),
        ),
      ),
    );
  }

  bool _isAlexaManagedItem(Map<String, dynamic> item) {
    // A Google Home row is never Alexa. Both use `linkUrl`, and without this
    // check the Google row fell into the Alexa OAuth flow (flutter_web_auth_2
    // → Custom Tab) instead of opening the Google Home app.
    if (_isGoogleManagedItem(item)) return false;
    final onTap = _map(item['onTap']);
    final action = (onTap?['action'] ?? onTap?['type'])?.toString().trim();
    if (action == 'alexaLink' ||
        action == 'alexaUnlink' ||
        action == 'alexaLinkStatus') {
      return true;
    }
    if (item['statusUrl'] != null ||
        item['linkUrl'] != null ||
        item['unlinkUrl'] != null ||
        onTap?['statusUrl'] != null ||
        onTap?['linkUrl'] != null ||
        onTap?['unlinkUrl'] != null) {
      return true;
    }
    final url = (onTap?['url'] ?? item['url'])?.toString().trim() ?? '';
    if (url.contains('/alexa/link')) return true;
    final id = item['id']?.toString().trim().toLowerCase() ?? '';
    return id == 'alexa' && url.isEmpty;
  }

  bool _isGoogleManagedItem(Map<String, dynamic> item) {
    final onTap = _map(item['onTap']);
    final action = (onTap?['action'] ?? onTap?['type'])?.toString().trim();
    if (action == 'googleAccountLink' ||
        action == 'googleLink' ||
        action == 'googleManage' ||
        action == 'googleLinkStatus') {
      return true;
    }
    final url = (onTap?['url'] ??
                onTap?['linkUrl'] ??
                item['url'] ??
                item['linkUrl'])
            ?.toString()
            .trim()
            .toLowerCase() ??
        '';
    if (url.contains('home.google.com') || url.contains('ha_linking')) {
      return true;
    }
    final id = item['id']?.toString().trim().toLowerCase() ?? '';
    return id == 'google_home' || id == 'googlehome';
  }

  Future<void> _showVoiceAssistantSheet(
    BuildContext context,
    Map<String, dynamic> component,
  ) {
    final sheet = _map(component['sheet']) ?? const <String, dynamic>{};
    final trigger = _map(component['trigger']) ?? const <String, dynamic>{};
    final style = _map(sheet['style']) ?? const <String, dynamic>{};
    final itemDefaults =
        _map(sheet['itemDefaults']) ?? const <String, dynamic>{};
    final defaultActionStyle =
        _map(itemDefaults['actionStyle']) ?? const <String, dynamic>{};
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final sheetBg = _cssColor(
          isDark
              ? (style['backgroundDark'] ?? style['background'])
              : (style['background'] ?? style['backgroundDark']),
        ) ??
        const Color(0xFF121826);
    final sheetIsDark = sheetBg.computeLuminance() < 0.5;
    final sheetRadius = _number(style['borderRadius']) ?? 26.0;
    final titleColor = _cssColor(style['titleColor']) ??
        (sheetIsDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A));
    final subtitleColor = _cssColor(style['subtitleColor']) ??
        (sheetIsDark ? const Color(0xFF94A3B8) : const Color(0xFF475569));
    final footerColor =
        _cssColor(style['footerColor']) ?? const Color(0xFF64748B);

    final title = sheet['title']?.toString().trim() ??
        trigger['title']?.toString().trim() ??
        'Voice Assistants';
    final subtitle = sheet['subtitle']?.toString().trim() ?? '';
    final footer = sheet['footer']?.toString().trim() ?? '';
    final heroIcon = sheet['heroIcon'];

    final defaultStatus =
        itemDefaults['statusLabel']?.toString().trim() ?? 'Not linked';
    final defaultActionLabel =
        itemDefaults['actionLabel']?.toString().trim() ?? 'Link account';

    final accentColor =
        _cssColor(defaultActionStyle['color']) ?? const Color(0xFF34D399);

    final rawItems = component['items'] is List
        ? component['items'] as List
        : const <dynamic>[];
    final items = <Map<String, dynamic>>[
      for (final raw in rawItems)
        if (_map(raw) case final item?) item,
    ];

    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return _VoiceAssistantSheetBody(
          state: state,
          items: items,
          isAlexaManagedItem: _isAlexaManagedItem,
          isGoogleManagedItem: _isGoogleManagedItem,
          onOpenExternalUrl: _openExternalUrl,
          cssColor: _cssColor,
          asNumber: _number,
          asMap: _map,
          buildHeroIcon: heroIcon == null
              ? null
              : () => _buildSchemaIconWidget(
                    sheetContext,
                    heroIcon,
                    size: 28,
                  ),
          buildRowIcon: (iconName) => _icons.buildNamed(
            sheetContext,
            name: iconName,
            width: 32,
            height: 32,
          ),
          sheetBg: sheetBg,
          sheetIsDark: sheetIsDark,
          sheetRadius: sheetRadius,
          titleColor: titleColor,
          subtitleColor: subtitleColor,
          footerColor: footerColor,
          accentColor: accentColor,
          title: title,
          subtitle: subtitle,
          footer: footer,
          defaultStatus: defaultStatus,
          defaultActionLabel: defaultActionLabel,
          defaultActionStyle: defaultActionStyle,
        );
      },
    );
  }

  Future<void> _openExternalUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  /// [device] (optional) makes `device.*` bindings available, e.g. the dual
  /// device on the dual-device page. My Devices passes none (unchanged).
  Widget _buildSummaryCard(
    BuildContext context,
    Map<String, dynamic> component, {
    Map<String, dynamic>? device,
  }) {
    final isDark = _isDarkMode(context);
    final style = _map(
          isDark
              ? (component['styleDark'] ?? component['style'])
              : component['style'],
        ) ??
        const <String, dynamic>{};
    final layout = _map(component['layout']) ?? const <String, dynamic>{};
    final padding = _edgeInsets(style['padding']) ?? EdgeInsets.zero;
    final radius = _number(style['borderRadius']);
    final marginBottom = _number(style['marginBottom']) ?? 0.0;
    final gap = _number(style['gap']) ?? 0.0;

    final zones = component['zones'];
    if (zones is! List) {
      return _schemaError(context, 'summaryCard.zones[]');
    }

    final children = <Widget>[];
    for (final raw in zones) {
      final zone = _map(raw);
      if (zone != null) {
        children.add(Expanded(
            child: _buildSummaryZone(context, zone, device: device)));
      }
    }

    return Padding(
      padding: EdgeInsets.only(bottom: marginBottom),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: _cssColor(style['background']),
          borderRadius: radius == null ? null : BorderRadius.circular(radius),
          border: _border(style['border']),
          boxShadow: _boxShadowList(style['shadow']),
        ),
        child: Row(
          mainAxisAlignment: _mainAxis(layout['justify']),
          crossAxisAlignment: _crossAxis(layout['align']),
          children: _horizontalGap(children, gap),
        ),
      ),
    );
  }

  Widget _buildSummaryZone(
    BuildContext context,
    Map<String, dynamic> zone, {
    Map<String, dynamic>? device,
  }) {
    final fields = zone['fields'];
    if (fields is! List) {
      return _schemaError(context, 'summaryCard.zones[].fields[]');
    }

    final children = <Widget>[];
    for (final raw in fields) {
      final field = _map(raw);
      if (field != null) {
        children.add(_buildSummaryField(context, field, device: device));
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: zone['id']?.toString() == 'right'
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: children,
    );
  }

  /// Summary `value` text: a "{{...}}" template is resolved (e.g.
  /// "{{generatedDate}} · {{screen.summary.total}} total"); plain text is
  /// shown as sent.
  dynamic _summaryValue(dynamic value, Map<String, dynamic>? device) =>
      value is String && value.contains('{{')
          ? state.resolveTemplate(value, device: device)
          : value;

  Widget _buildSummaryField(
    BuildContext context,
    Map<String, dynamic> field, {
    Map<String, dynamic>? device,
  }) {
    switch (field['type']?.toString()) {
      case 'text':
        final value = field.containsKey('bind')
            ? state.readBinding(field['bind'].toString(), device: device)
            : _summaryValue(field['value'], device);
        return Text(
          _clean(value),
          style: _textStyle(
            context,
            typographyName: field['typography']?.toString(),
          ),
        );

      case 'metric':
        final value = field.containsKey('bind')
            ? state.readBinding(field['bind'].toString(), device: device)
            : _summaryValue(field['value'], device);
        final suffix = field['suffix']?.toString() ?? '';
        final fallback = field['fallback']?.toString() ?? '';
        return Text(
          value == null
              ? fallback
              : '${_clean(value)}${suffix.isEmpty ? '' : ' $suffix'}',
          style: _textStyle(
            context,
            typographyName: field['typography']?.toString(),
          ),
        );

      case 'icon':
        final iconName = field['icon']?.toString();
        final container = _map(field['container']) ?? const <String, dynamic>{};
        if (iconName == null || iconName.isEmpty) {
          return _schemaError(context, 'summaryCard icon field.icon');
        }

        final width = _number(container['width']);
        final height = _number(container['height']);
        final radius = _number(container['borderRadius']);
        final color = _cssColor(container['color']) ??
            Theme.of(context).colorScheme.onSurface;

        return Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: _cssColor(container['background']),
            gradient: _gradient(container['background']?.toString()),
            borderRadius: radius == null ? null : BorderRadius.circular(radius),
          ),
          child: Center(
            child: _icons.buildNamed(context, name: iconName, color: color),
          ),
        );

      default:
        return _schemaError(
          context,
          'Unsupported summary field type: ${field['type']}',
        );
    }
  }

  Widget _buildDeviceGrid(BuildContext context, Map<String, dynamic> grid) {
    final canonicalGrid = _findComponentByType(state.schema, 'deviceGrid');

    final rootLayout =
        _findMapByKey(state.schema, 'layout') ?? const <String, dynamic>{};

    final rootGrid = _map(rootLayout['grid']) ??
        _findNamedGridLayout(state.schema) ??
        const <String, dynamic>{};

    final devices = List<Map<String, dynamic>>.from(state.filteredDevices);
    final sort =
        grid['sort']?.toString() ?? state.theme['deviceSort']?.toString();

    if (sort == 'onlineFirst') {
      devices.sort((a, b) {
        final aa = a['online'] == true ? 1 : 0;
        final bb = b['online'] == true ? 1 : 0;
        return bb.compareTo(aa);
      });
    }

    final schemaRuntime = SchemaRuntime(state.schema);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Resolve responsiveLayout / responsiveOverrides dynamically against
        // the actual logical viewport width (screen width) rather than nested/padded
        // inner width, matching lib/sdui/renderer.dart line 431.
        final mediaWidth =
            MediaQuery.maybeSizeOf(context)?.width ?? constraints.maxWidth;
        final responsiveGrid = schemaRuntime.resolveResponsiveMap(
          grid,
          mediaWidth,
          logicalHeight:
              constraints.maxHeight.isFinite ? constraints.maxHeight : null,
        );

        int? columns = _int(responsiveGrid['columns']) ??
            _int(grid['columns']) ??
            _int(canonicalGrid?['columns']) ??
            _int(rootGrid['columns']);

        // Universal smartphone safeguard: On smartphone screens (mediaWidth < 600),
        // ensure the IoT device grid renders the 2-column dashboard layout if
        // the base or canonical schema specifies 2 columns.
        if (columns == 1 && mediaWidth >= 320.0 && mediaWidth < 600.0) {
          final baseCols = _int(grid['columns']) ??
              _int(canonicalGrid?['columns']) ??
              _int(rootGrid['columns']);
          if (baseCols != null && baseCols >= 2) {
            columns = baseCols;
          }
        }

        if (columns == null || columns <= 0) {
          return _schemaError(
            context,
            'deviceGrid.columns / layout.grid.columns',
          );
        }

        final declaredGap = _number(responsiveGrid['gap']) ??
            _number(grid['gap']) ??
            _number(canonicalGrid?['gap']) ??
            _number(rootGrid['gap']) ??
            _number(state.theme['gridGap']);
        final gap = declaredGap ?? 0.0;

        final deviceCount = devices.length;
        if (deviceCount == 0) {
          if (state.isSearchVisible && state.searchQuery.trim().isNotEmpty) {
            return _buildEmptySearchState(context, state.searchQuery.trim());
          }
          return _buildEmptyGridState(context);
        }

        // Render in symmetric rows with IntrinsicHeight so all cards in a row
        // share uniform vertical balance without jagged heights.
        final rows = <Widget>[];
        for (var i = 0; i < deviceCount; i += columns) {
          if (i > 0) {
            rows.add(SizedBox(height: gap));
          }

          final rowCards = <Widget>[];
          for (var j = 0; j < columns; j++) {
            if (j > 0) {
              rowCards.add(SizedBox(width: gap));
            }
            final index = i + j;
            if (index < deviceCount) {
              rowCards.add(
                Expanded(
                  child: _buildDeviceCard(
                    context,
                    responsiveGrid,
                    devices[index],
                  ),
                ),
              );
            } else {
              rowCards.add(const Expanded(child: SizedBox.shrink()));
            }
          }

          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rowCards,
              ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: rows,
        );
      },
    );
  }

  /// Turns the page components into a list of slivers so the scroll view builds
  /// lazily: consecutive non-grid components are grouped into lazy SliverLists
  /// (preserving the earlier per-component laziness + RepaintBoundary), and each
  /// `deviceGrid` becomes its own lazy SliverList-of-rows via
  /// [_buildDeviceGridSliver]. This replaces the previous single eager grid
  /// build (a Column of all rows) that blocked the first frame on open.
  List<Widget> _buildComponentSlivers(
    BuildContext context,
    List<Map<String, dynamic>> components,
    SchemaRuntime schemaRuntime, {
    required double viewportWidth,
    required double viewportHeight,
    required String orientation,
    required EdgeInsets pagePadding,
  }) {
    final slivers = <Widget>[];
    var runStart = 0;

    void flushRun(int endExclusive) {
      if (endExclusive <= runStart) return;
      final start = runStart;
      final count = endExclusive - start;
      slivers.add(
        SliverPadding(
          padding: EdgeInsets.only(
            left: pagePadding.left,
            right: pagePadding.right,
          ),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final resolved = schemaRuntime.resolveResponsiveMap(
                  components[start + i],
                  viewportWidth,
                  logicalHeight: viewportHeight,
                  orientation: orientation,
                );
                return RepaintBoundary(
                  child: _buildComponent(context, resolved),
                );
              },
              childCount: count,
            ),
          ),
        ),
      );
    }

    for (var i = 0; i < components.length; i++) {
      if (components[i]['type']?.toString() == 'deviceGrid') {
        flushRun(i);
        slivers.add(
          _buildDeviceGridSliver(
            context,
            components[i],
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            orientation: orientation,
            pagePadding: pagePadding,
            schemaRuntime: schemaRuntime,
          ),
        );
        runStart = i + 1;
      }
    }
    flushRun(components.length);
    return slivers;
  }

  /// Lazy sliver version of the device grid: a SliverList whose children are the
  /// grid rows, so only the rows (and therefore device cards) in/near the
  /// viewport are built and laid out. Each row keeps the same IntrinsicHeight
  /// Row layout as [_buildDeviceGrid], so the visual result is identical — only
  /// the build is incremental. Column/gap resolution and empty/search states
  /// mirror [_buildDeviceGrid] exactly.
  Widget _buildDeviceGridSliver(
    BuildContext context,
    Map<String, dynamic> grid, {
    required double viewportWidth,
    required double viewportHeight,
    required String orientation,
    required EdgeInsets pagePadding,
    required SchemaRuntime schemaRuntime,
  }) {
    final horizontalPadding = EdgeInsets.only(
      left: pagePadding.left,
      right: pagePadding.right,
    );

    final canonicalGrid = _findComponentByType(state.schema, 'deviceGrid');
    final rootLayout =
        _findMapByKey(state.schema, 'layout') ?? const <String, dynamic>{};
    final rootGrid = _map(rootLayout['grid']) ??
        _findNamedGridLayout(state.schema) ??
        const <String, dynamic>{};

    final devices = List<Map<String, dynamic>>.from(state.filteredDevices);
    final sort =
        grid['sort']?.toString() ?? state.theme['deviceSort']?.toString();
    if (sort == 'onlineFirst') {
      devices.sort((a, b) {
        final aa = a['online'] == true ? 1 : 0;
        final bb = b['online'] == true ? 1 : 0;
        return bb.compareTo(aa);
      });
    }

    final responsiveGrid = schemaRuntime.resolveResponsiveMap(
      grid,
      viewportWidth,
      logicalHeight: viewportHeight,
      orientation: orientation,
    );

    int? columns = _int(responsiveGrid['columns']) ??
        _int(grid['columns']) ??
        _int(canonicalGrid?['columns']) ??
        _int(rootGrid['columns']);
    if (columns == 1 && viewportWidth >= 320.0 && viewportWidth < 600.0) {
      final baseCols = _int(grid['columns']) ??
          _int(canonicalGrid?['columns']) ??
          _int(rootGrid['columns']);
      if (baseCols != null && baseCols >= 2) columns = baseCols;
    }

    if (columns == null || columns <= 0) {
      return SliverPadding(
        padding: horizontalPadding,
        sliver: SliverToBoxAdapter(
          child: _schemaError(
            context,
            'deviceGrid.columns / layout.grid.columns',
          ),
        ),
      );
    }

    final declaredGap = _number(responsiveGrid['gap']) ??
        _number(grid['gap']) ??
        _number(canonicalGrid?['gap']) ??
        _number(rootGrid['gap']) ??
        _number(state.theme['gridGap']);
    final gap = declaredGap ?? 0.0;

    final deviceCount = devices.length;
    if (deviceCount == 0) {
      final empty =
          (state.isSearchVisible && state.searchQuery.trim().isNotEmpty)
              ? _buildEmptySearchState(context, state.searchQuery.trim())
              : _buildEmptyGridState(context);
      return SliverPadding(
        padding: horizontalPadding,
        sliver: SliverToBoxAdapter(child: empty),
      );
    }

    final cols = columns;
    final rowCount = (deviceCount + cols - 1) ~/ cols;

    return SliverPadding(
      padding: horizontalPadding,
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, rowIndex) {
            final rowCards = <Widget>[];
            for (var j = 0; j < cols; j++) {
              if (j > 0) rowCards.add(SizedBox(width: gap));
              final index = rowIndex * cols + j;
              if (index < deviceCount) {
                rowCards.add(
                  Expanded(
                    child: _buildDeviceCard(
                      context,
                      responsiveGrid,
                      devices[index],
                    ),
                  ),
                );
              } else {
                rowCards.add(const Expanded(child: SizedBox.shrink()));
              }
            }
            return Padding(
              padding: EdgeInsets.only(top: rowIndex == 0 ? 0 : gap),
              child: RepaintBoundary(
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: rowCards,
                  ),
                ),
              ),
            );
          },
          childCount: rowCount,
        ),
      ),
    );
  }

  Widget _buildDeviceCard(
    BuildContext context,
    Map<String, dynamic> grid,
    Map<String, dynamic> device,
  ) {
    final card = _map(grid['card']);
    if (card == null) {
      return _schemaError(context, 'deviceGrid.card');
    }

    final isDark = _isDarkMode(context);
    final online = device['online'] == true;
    final darkStates = isDark ? _map(card['statesDark']) : null;
    final lightStates = _map(card['states']);
    final states = darkStates ?? lightStates;
    final stateStyle = _map(states?[online ? 'online' : 'offline']) ??
        const <String, dynamic>{};

    final rootCard = _map(_map(state.schema['layout'])?['card']);

    final minHeight =
        _number(card['minHeight']) ?? _number(rootCard?['minHeight']);
    final radius =
        _number(card['borderRadius']) ?? _number(state.theme['cardRadius']);
    final padding = _edgeInsets(card['padding']) ??
        _edgeInsets(rootCard?['padding']) ??
        EdgeInsets.zero;

    final rawStateBg = stateStyle['background']?.toString();
    final rawStateGrad = stateStyle['gradient']?.toString();
    final rawThemeSurface =
        state.theme[online ? 'surfaceOnline' : 'surfaceOffline']?.toString();

    final themeSurface = _cssColor(rawThemeSurface);
    final stateBg = _cssColor(rawStateBg);
    // When dark mode is active on an older schema that lacks `statesDark`,
    // prefer a dark `themes.presets.dark.surfaceOffline` over a baked white
    // `states.offline.background`.
    final background = (isDark &&
            !online &&
            darkStates == null &&
            themeSurface != null &&
            themeSurface.computeLuminance() < 0.5)
        ? themeSurface
        : (stateBg ?? themeSurface);

    Gradient? cardGradient = _gradient(rawStateGrad) ??
        _gradient(rawStateBg) ??
        _gradient(rawThemeSurface);
    final bool applyDarkOnlineGreenWash =
        isDark && online && cardGradient == null && !_isGreenColor(background);
    if (applyDarkOnlineGreenWash) {
      cardGradient = const RadialGradient(
        center: Alignment(-0.25, -0.85),
        radius: 1.35,
        colors: <Color>[
          Color(0xFF395B27),
          Color(0xFF22351A),
          Color(0xFF121513),
        ],
        stops: <double>[0.0, 0.50, 1.0],
      );
    }

    final Border? cardBorder = _border(stateStyle['border']) ??
        (applyDarkOnlineGreenWash
            ? Border.all(
                color: const Color.fromRGBO(163, 230, 53, 0.22),
                width: 1.0,
              )
            : null);

    final themeFg = _cssColor(
      state.theme[online ? 'textOnDark' : 'textPrimary'],
    );
    final stateFg = _cssColor(stateStyle['color']);
    final foreground = (isDark &&
            !online &&
            darkStates == null &&
            themeFg != null &&
            themeFg.computeLuminance() >= 0.5)
        ? themeFg
        : (stateFg ?? themeFg ?? Theme.of(context).colorScheme.onSurface);

    final zones = card['zones'];
    final fieldMap = _map(card['fields']);
    final declaredFieldList = card['fields'] is List
        ? List<dynamic>.from(card['fields'] as List)
        : null;

    final children = <Widget>[];

    if (zones is List && fieldMap != null) {
      // Rich presentation contract: render exactly the declared zones and
      // typed field definitions.
      for (final raw in zones) {
        final zone = _map(raw);
        if (zone != null) {
          children.add(
            _buildCardZone(
              context,
              zone: zone,
              fields: fieldMap,
              device: device,
              online: online,
              foreground: foreground,
              stateStyle: stateStyle,
            ),
          );
        }
      }
    } else if (declaredFieldList != null) {
      // Minimal declarative contract: the schema still explicitly tells us
      // which device properties belong on the card. Render those values with
      // neutral framework presentation; do not guess product-specific layout.
      children.add(
        _buildDeclaredFieldList(
          context,
          fieldIds: declaredFieldList,
          device: device,
          foreground: foreground,
        ),
      );

      logDebug(
        '[IOT_SDUI][CARD] minimal declared-fields contract '
        'fields=${declaredFieldList.join(",")}',
      );
    } else {
      return _schemaError(
        context,
        'deviceGrid.card.fields[] or card.zones[] + card.fields{}',
      );
    }

    Widget body = Container(
      constraints:
          minHeight == null ? null : BoxConstraints(minHeight: minHeight),
      padding: padding,
      decoration: BoxDecoration(
        color: cardGradient == null ? background : null,
        gradient: cardGradient,
        borderRadius: radius == null ? null : BorderRadius.circular(radius),
        border: cardBorder,
        boxShadow: _boxShadowList(stateStyle['shadow']),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );

    final onTap = _map(card['onTap']);
    if (card['clickable'] == true &&
        onTap != null &&
        state.canExecuteAction(onTap, device: device)) {
      body = InkWell(
        borderRadius: radius == null ? null : BorderRadius.circular(radius),
        onTap: () async {
          // Dual card (navigate.type dualDevices / is_dual): open the picker
          // of its paired models instead of a single Device SDUI.
          if (state.isDualDevice(device)) {
            if (!state.actionRequestsOpenDevice(onTap)) {
              unawaited(state.executeAction(onTap, device: device));
            }
            await _openDualPicker(context, grid, device);
            return;
          }
          // If the schema explicitly owns navigation, execute its sequence as
          // published. Otherwise keep the legacy cardClick event, but do not
          // block Device SDUI navigation on that optional network request.
          if (state.actionRequestsOpenDevice(onTap)) {
            await state.executeAction(onTap, device: device);
            return;
          }

          unawaited(state.executeAction(onTap, device: device));
          if (state.canOpenDevice(device)) {
            await state.openDevice(device);
          }
        },
        child: body,
      );
    }

    return body;
  }

  Future<void> _openDualPicker(
    BuildContext context,
    Map<String, dynamic> grid,
    Map<String, dynamic> device,
  ) async {
    // The picker shares the My Devices header search. The text typed to find
    // the dual card must not hide its models, so the picker starts with an
    // empty search; the My Devices search comes back when it closes.
    final restoreSearch = state.beginScopedSearch();
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => _IotDualDevicePickerPage(
            renderer: this,
            grid: grid,
            parent: device,
          ),
        ),
      );
    } finally {
      restoreSearch();
    }
  }

  Widget _buildDeclaredFieldList(
    BuildContext context, {
    required List<dynamic> fieldIds,
    required Map<String, dynamic> device,
    required Color foreground,
  }) {
    final widgets = <Widget>[];

    for (final rawId in fieldIds) {
      final id = rawId?.toString().trim() ?? '';
      if (id.isEmpty || !device.containsKey(id)) {
        continue;
      }
      if (_isCardFieldHidden(device, id)) continue;

      final value = device[id];
      if (value == null) {
        continue;
      }

      // This is deliberately type-driven rather than name-driven. No device,
      // brand, field-name, or schema-version mapping is hardcoded.
      if (value is bool) {
        widgets.add(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: Text(
                  id,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: foreground),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                value
                    ? Icons.check_circle_outline
                    : Icons.radio_button_unchecked,
                size: 16,
                color: foreground,
              ),
            ],
          ),
        );
        continue;
      }

      final rawText = value.toString().trim();
      if (rawText.isEmpty || rawText.toUpperCase() == 'NULL') {
        continue;
      }

      final uri = Uri.tryParse(rawText);
      final looksLikeNetworkImage = uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          RegExp(
            r'\.(png|jpe?g|webp|gif|bmp|svg)(?:$|\?)',
            caseSensitive: false,
          ).hasMatch(uri.path);

      if (looksLikeNetworkImage) {
        widgets.add(
          CachedNetworkImage(
            imageUrl: rawText,
            cacheManager: SduiNetworkImageCache.manager,
            fit: BoxFit.contain,
            placeholder: (_, __) => const SizedBox(
              width: 40,
              height: 40,
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            ),
            errorWidget: (_, __, ___) => const SizedBox.shrink(),
          ),
        );
        continue;
      }

      widgets.add(
        Text(
          rawText,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: foreground),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: _verticalGap(widgets, 0.0),
    );
  }

  Widget _buildCardZone(
    BuildContext context, {
    required Map<String, dynamic> zone,
    required Map<String, dynamic> fields,
    required Map<String, dynamic> device,
    required bool online,
    required Color foreground,
    required Map<String, dynamic> stateStyle,
  }) {
    final ids = zone['fields'];
    if (ids is! List) {
      return _schemaError(context, 'card.zones[].fields[]');
    }

    final zoneIsRow =
        (_map(zone['layout'])?['type']?.toString().toLowerCase() ?? '') ==
            'row';
    final widgets = <Widget>[];
    for (final rawId in ids) {
      final id = rawId.toString();
      if (_isCardFieldHidden(device, id)) continue;
      final field = _map(fields[id]);
      if (field == null) {
        widgets.add(_schemaError(context, 'card.fields.$id'));
        continue;
      }

      if (field.containsKey('showWhen') &&
          !state.resolveCondition(
            field['showWhen'],
            device: device,
            fallback: false,
          )) {
        continue;
      }

      final built = _buildCardField(
        context,
        id: id,
        field: field,
        device: device,
        online: online,
        foreground: foreground,
        stateStyle: stateStyle,
      );
      // style.display inline / inline-flex (e.g. dualBadge): sit on the same
      // line as the previous field, like the web card; marginLeft is the gap.
      final fieldStyle = _map(field['style']);
      final display =
          (fieldStyle?['display'] ?? field['display'])?.toString() ?? '';
      if (!zoneIsRow && display.startsWith('inline') && widgets.isNotEmpty) {
        final previous = widgets.removeLast();
        widgets.add(Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Flexible(child: previous),
            SizedBox(
              width: _number(fieldStyle?['marginLeft'] ?? field['marginLeft']) ??
                  0.0,
            ),
            built,
          ],
        ));
        continue;
      }
      widgets.add(built);
    }

    final layout = _map(zone['layout']) ?? const <String, dynamic>{};
    final layoutType = layout['type']?.toString().toLowerCase() ?? 'column';
    final gap = _number(zone['gap']) ?? 0.0;

    Widget content = layoutType == 'row'
        ? Row(
            mainAxisAlignment: _mainAxis(layout['justify']),
            crossAxisAlignment: _crossAxis(layout['align']),
            children: _horizontalGap(widgets, gap),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: _crossAxis(layout['align']),
            children: _verticalGap(widgets, gap),
          );

    final top = _number(zone['paddingTop']) ?? 0.0;
    final bottom = (_number(zone['paddingBottom']) ?? 0.0) +
        (_number(zone['marginBottom']) ?? 0.0);
    final minHeight = _number(zone['minHeight']);

    if (minHeight != null) {
      content = ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: content,
      );
    }

    return Padding(
      padding: EdgeInsets.only(top: top, bottom: bottom),
      child: content,
    );
  }

  Widget _buildCardField(
    BuildContext context, {
    required String id,
    required Map<String, dynamic> field,
    required Map<String, dynamic> device,
    required bool online,
    required Color foreground,
    required Map<String, dynamic> stateStyle,
  }) {
    switch (field['type']?.toString()) {
      case 'image':
        return _buildImageField(
          context,
          id: id,
          field: field,
          device: device,
          online: online,
          foreground: foreground,
          stateStyle: stateStyle,
        );
      case 'svg':
        return _buildSvgField(
          context,
          field: field,
          online: online,
          foreground: foreground,
        );
      case 'deviceIcon':
        return _buildDeviceIconField(
          context,
          id: id,
          field: field,
          device: device,
          online: online,
          foreground: foreground,
          stateStyle: stateStyle,
        );
      case 'icon':
        return _buildIconField(
          context,
          id: id,
          field: field,
          device: device,
          online: online,
          foreground: foreground,
        );
      case 'text':
        dynamic sourceValue;
        if (field.containsKey('bindPower')) {
          final powerValue =
              state.resolveTemplate(field['bindPower'], device: device) == true;
          sourceValue =
              powerValue ? field['valueOnline'] : field['valueOffline'];
        } else if (online && field.containsKey('valueOnline')) {
          sourceValue = field['valueOnline'];
        } else if (!online && field.containsKey('valueOffline')) {
          sourceValue = field['valueOffline'];
        } else {
          sourceValue = field['value'];
        }

        final value = state.resolveTemplate(sourceValue, device: device);
        return Text(
          _clean(value),
          maxLines: _lineClamp(field),
          overflow: TextOverflow.ellipsis,
          style: _textStyle(
            context,
            typographyName: field['typography']?.toString(),
            online: online,
            fallbackColor: foreground,
          ),
        );
      case 'badge':
        return _buildBadgeField(
          context,
          field: field,
          device: device,
          online: online,
          foreground: foreground,
        );
      case 'status':
        return _buildStatusField(
          context,
          field: field,
          device: device,
          online: online,
          foreground: foreground,
        );
      case 'toggle':
        return _buildToggleField(
          context,
          field: field,
          device: device,
          online: online,
        );
      default:
        return _schemaError(
          context,
          'Unsupported card field type for $id: ${field['type']}',
        );
    }
  }

  Widget _buildImageField(
    BuildContext context, {
    required String id,
    required Map<String, dynamic> field,
    required Map<String, dynamic> device,
    required bool online,
    required Color foreground,
    required Map<String, dynamic> stateStyle,
  }) {
    final src =
        state.resolveTemplate(field['src'], device: device)?.toString() ?? '';
    final width = _number(field['width']);
    final height = _number(field['height']);
    final radius = _number(field['borderRadius']);
    final fit = _boxFit(field['objectFit']?.toString());

    final isDark = _isDarkMode(context);
    final container = _map(field['container']);
    final containerState = _resolveContainerState(
      container,
      online: online,
      isDark: isDark,
    );

    final containerWidth = _number(container?['width']) ?? width;
    final containerHeight = _number(container?['height']) ?? height;
    final containerRadius = _number(container?['borderRadius']) ?? radius;

    Widget renderFallbackDescriptor(Map<String, dynamic> fallback) {
      final type = fallback['type']?.toString().trim();

      if (type == 'deviceIcon') {
        final iconSize = _number(fallback['iconSize']);
        if (iconSize == null) {
          return _schemaError(context, 'card.fields.$id fallback iconSize');
        }

        final matchValue = _resolveDeviceFallbackValue(
          device,
          fallback['resolveFrom']?.toString(),
        );

        final declaredStroke = _cssColor(
          fallback[online ? 'strokeOnline' : 'strokeOffline'],
        );

        // Prefer an explicitly declared schema stroke. If omitted, use the
        // already-resolved card foreground (schema theme textOnDark/textPrimary).
        // Do not invent contrast whites/greys in the client.
        final resolvedIconColor = declaredStroke ?? foreground;

        return _icons.buildForDevice(
          context,
          device: device,
          matchValue: matchValue,
          size: iconSize,
          color: resolvedIconColor,
        );
      }

      if (type == 'initial') {
        final source = _resolveDeviceFallbackValue(
          device,
          fallback['resolveFrom']?.toString(),
        );

        final cleaned = _clean(source);
        final initial =
            cleaned.isEmpty ? '' : cleaned.characters.first.toUpperCase();

        return Center(
          child: Text(
            initial,
            style: _textStyle(
              context,
              inline: _map(fallback['typography']),
              fallbackColor: foreground,
            ),
          ),
        );
      }

      return const SizedBox.shrink();
    }

    Widget fallback() {
      // New schema contract supports an ordered fallback chain.
      final chain = field['fallbackChain'];
      if (chain is List) {
        for (final raw in chain) {
          final descriptor = _map(raw);
          if (descriptor == null) continue;

          final type = descriptor['type']?.toString().trim();
          if (type == 'deviceIcon') {
            return renderFallbackDescriptor(descriptor);
          }

          if (type == 'initial') {
            final value = _resolveDeviceFallbackValue(
              device,
              descriptor['resolveFrom']?.toString(),
            );
            if (_clean(value).isNotEmpty) {
              return renderFallbackDescriptor(descriptor);
            }
          }
        }
      }

      final rawFallback = field['fallback'];

      if (rawFallback == 'initial') {
        final brand = _resolveDeviceFallbackValue(
          device,
          'brand_name|brandName',
        );

        final cleaned = _clean(brand);
        final initial =
            cleaned.isEmpty ? '' : cleaned.characters.first.toUpperCase();

        return Center(
          child: Text(
            initial,
            style: _textStyle(
              context,
              inline: _map(field['fallbackTypography']),
              fallbackColor: foreground,
            ),
          ),
        );
      }

      final descriptor = _map(rawFallback);
      if (descriptor != null) {
        return renderFallbackDescriptor(descriptor);
      }

      // Device records in the 2.2.1 schema may already contain a completely
      // resolved SVG even when no explicit field fallback object is present.
      if (_map(device['resolvedIcon']) != null ||
          device['resolvedIconSvg']?.toString().trim().isNotEmpty == true) {
        final size =
            _number(field['height']) ?? _number(field['width']) ?? 24.0;

        final matchValue = _resolveDeviceFallbackValue(
          device,
          'device_type|product_name|brand_name',
        );

        return _icons.buildForDevice(
          context,
          device: device,
          matchValue: matchValue,
          size: size,
          color: foreground,
        );
      }

      return const SizedBox.shrink();
    }

    Widget image;
    if (src.isEmpty || src.toUpperCase() == 'NULL') {
      image = fallback();
    } else {
      final uri = state.resolveUrl(src);
      if (uri != null && (uri.host == 'localhost' || uri.host == '127.0.0.1')) {
        image = _schemaError(context, 'Image URL uses localhost');
      } else {
        // Current IoT schemas can explicitly declare logical dimensions.
        // In that mode numeric schema sizes are already Flutter logical pixels
        // and must not be multiplied by the legacy 375px screen scale.
        final schemaRuntime = SchemaRuntime(state.schema);
        final responsive = schemaRuntime.responsive;
        final scaleLegacyDimensions =
            responsive?['scaleLegacyDimensions'] != false &&
                !schemaRuntime.usesLogicalDimensions;
        final r = scaleLegacyDimensions ? ResponsiveUtil.of(context) : null;
        final scaledWidth =
            width == null ? null : (r == null ? width : r.scale(width));
        final scaledHeight =
            height == null ? null : (r == null ? height : r.scale(height));
        image = CachedNetworkImage(
          imageUrl: uri?.toString() ?? src,
          cacheManager: SduiNetworkImageCache.manager,
          width: scaledWidth,
          height: scaledHeight,
          fit: fit,
          placeholder: (_, __) => SizedBox(
            width: scaledWidth,
            height: scaledHeight,
            child: const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          errorWidget: (_, __, ___) => fallback(),
        );
      }
    }

    final imageOpacity =
        (_number(stateStyle['imageOpacity']) ?? 1.0).clamp(0.0, 1.0).toDouble();
    final grayscale = _grayscale(stateStyle['imageFilter']?.toString());

    if (grayscale != null && grayscale > 0) {
      image = ColorFiltered(
        colorFilter: ColorFilter.matrix(_grayscaleMatrix(grayscale)),
        child: image,
      );
    }
    if (imageOpacity != 1.0) {
      image = Opacity(opacity: imageOpacity, child: image);
    }

    Widget result = Center(child: image);
    if (containerWidth != null || containerHeight != null) {
      result = SizedBox(
        width: containerWidth,
        height: containerHeight,
        child: result,
      );
    }
    if (radius != null) {
      result = ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: result,
      );
    }
    if (container != null) {
      final rawBg = _cssColor(containerState?['background']);
      final useDarkFallback = isDark &&
          !online &&
          id != 'brandLogo' &&
          container['offlineDark'] == null &&
          rawBg != null &&
          rawBg.computeLuminance() > 0.7;
      result = Container(
        width: containerWidth,
        height: containerHeight,
        decoration: BoxDecoration(
          color: useDarkFallback ? Colors.white.withValues(alpha: 0.08) : rawBg,
          borderRadius: containerRadius == null
              ? null
              : BorderRadius.circular(containerRadius),
          border: useDarkFallback
              ? Border.all(color: Colors.white.withValues(alpha: 0.14))
              : _border(containerState?['border']),
        ),
        child: result,
      );
    }

    return result;
  }

  String _resolveDeviceFallbackValue(
    Map<String, dynamic> device,
    String? expression,
  ) {
    final raw = expression?.trim() ?? '';
    if (raw.isEmpty) return '';

    // Schema uses pipe-separated candidate properties, e.g.
    // device_type|product_name|brand_name.
    for (final candidateRaw in raw.split('|')) {
      var candidate = candidateRaw.trim();
      if (candidate.startsWith('device.')) {
        candidate = candidate.substring('device.'.length);
      }

      if (candidate.isEmpty) continue;

      final value = device[candidate];
      final cleaned = _clean(value);

      if (cleaned.isNotEmpty) {
        return cleaned;
      }
    }

    return '';
  }

  Widget _buildSvgField(
    BuildContext context, {
    required Map<String, dynamic> field,
    required bool online,
    required Color foreground,
  }) {
    final isDark = _isDarkMode(context);
    final size = _number(field['containerSize']);
    final iconSize = _number(field['iconSize']);
    final explicitColor = _cssColor(
      isDark && !online
          ? (field['colorOfflineDark'] ?? field['colorOffline'])
          : field[online ? 'colorOnline' : 'colorOffline'],
    );
    final color = (isDark &&
            !online &&
            field['colorOfflineDark'] == null &&
            explicitColor != null &&
            explicitColor.computeLuminance() < 0.35)
        ? foreground
        : (explicitColor ?? foreground);
    final opacity = _number(field[online ? 'opacityOnline' : 'opacityOffline']);

    return SizedBox(
      width: size,
      height: size,
      child: Center(
        child: _icons.buildDefinition(
          context,
          definition: field,
          width: iconSize,
          height: iconSize,
          color: color,
          opacity: opacity,
        ),
      ),
    );
  }

  Widget _buildDeviceIconField(
    BuildContext context, {
    required String id,
    required Map<String, dynamic> field,
    required Map<String, dynamic> device,
    required bool online,
    required Color foreground,
    required Map<String, dynamic> stateStyle,
  }) {
    final iconSize = _number(field['iconSize']) ?? 24.0;
    final matchValue = _resolveDeviceFallbackValue(
      device,
      field['resolveFrom']?.toString(),
    );

    final declaredStroke = _cssColor(
          field[online ? 'strokeOnline' : 'strokeOffline'],
        ) ??
        _cssColor(field['color']);

    final resolvedIconColor = declaredStroke ?? foreground;

    Widget icon = _icons.buildForDevice(
      context,
      device: device,
      matchValue: matchValue,
      size: iconSize,
      color: resolvedIconColor,
    );

    final container = _map(field['container']);
    if (container != null) {
      final isDark = _isDarkMode(context);
      final containerWidth = _number(container['width']);
      final containerHeight = _number(container['height']);
      final containerRadius = _number(container['borderRadius']);
      final containerState = _resolveContainerState(
        container,
        online: online,
        isDark: isDark,
      );
      final rawBg =
          _cssColor(containerState?['background'] ?? container['background']);
      final useDarkFallback = isDark &&
          !online &&
          container['offlineDark'] == null &&
          rawBg != null &&
          rawBg.computeLuminance() > 0.7;
      final border = containerState?['border'] ?? container['border'];

      icon = Container(
        width: containerWidth,
        height: containerHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: useDarkFallback ? Colors.white.withValues(alpha: 0.08) : rawBg,
          borderRadius: containerRadius == null
              ? null
              : BorderRadius.circular(containerRadius),
          border: useDarkFallback
              ? Border.all(color: Colors.white.withValues(alpha: 0.14))
              : _border(border),
        ),
        child: icon,
      );
    }

    return Center(child: icon);
  }

  Widget _buildIconField(
    BuildContext context, {
    required String id,
    required Map<String, dynamic> field,
    required Map<String, dynamic> device,
    required bool online,
    required Color foreground,
  }) {
    final iconName =
        field['name']?.toString() ?? field['icon']?.toString() ?? '';
    final iconSize =
        _number(field['size']) ?? _number(field['iconSize']) ?? 24.0;
    final declaredColor = _cssColor(
          field[online ? 'strokeOnline' : 'strokeOffline'],
        ) ??
        _cssColor(field['color']);
    final resolvedColor = declaredColor ?? foreground;

    Widget icon = _icons.buildNamed(
      context,
      name: iconName,
      width: iconSize,
      height: iconSize,
      color: resolvedColor,
    );

    final container = _map(field['container']);
    if (container != null) {
      final isDark = _isDarkMode(context);
      final containerWidth = _number(container['width']);
      final containerHeight = _number(container['height']);
      final containerRadius = _number(container['borderRadius']);
      final containerState = _resolveContainerState(
        container,
        online: online,
        isDark: isDark,
      );
      final rawBg =
          _cssColor(containerState?['background'] ?? container['background']);
      final useDarkFallback = isDark &&
          !online &&
          container['offlineDark'] == null &&
          rawBg != null &&
          rawBg.computeLuminance() > 0.7;
      final border = containerState?['border'] ?? container['border'];

      icon = Container(
        width: containerWidth,
        height: containerHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: useDarkFallback ? Colors.white.withValues(alpha: 0.08) : rawBg,
          borderRadius: containerRadius == null
              ? null
              : BorderRadius.circular(containerRadius),
          border: useDarkFallback
              ? Border.all(color: Colors.white.withValues(alpha: 0.14))
              : _border(border),
        ),
        child: icon,
      );
    }

    return Center(child: icon);
  }

  /// Device-record key holding card field ids to skip for that card only
  /// (dual selection screen `hideFields`). Set by the app, never by the server.
  static const String hiddenCardFieldsKey = '_hideCardFields';

  bool _isCardFieldHidden(Map<String, dynamic> device, String id) {
    final hidden = device[hiddenCardFieldsKey];
    return hidden is Iterable && hidden.contains(id);
  }

  /// `type: badge` card field (e.g. dualBadge): a pill whose text, colours,
  /// border, radius, padding and typography all come from the field. Per-state
  /// styles may be given as online/offline (and onlineDark/offlineDark) maps
  /// or under `states`; nothing is drawn when the value is empty.
  Widget _buildBadgeField(
    BuildContext context, {
    required Map<String, dynamic> field,
    required Map<String, dynamic> device,
    required bool online,
    required Color foreground,
  }) {
    final rawText = _clean(state.resolveTemplate(
      field['value'] ?? field['label'],
      device: device,
    ));
    if (rawText.isEmpty) return const SizedBox.shrink();

    final isDark = _isDarkMode(context);
    final key = online ? 'online' : 'offline';
    final states = _map(field['states']);
    final baseStyle = _map(field['style']);
    final stateStyle = (isDark ? _map(field['${key}Dark']) : null) ??
        (isDark ? _map(baseStyle?['${key}Dark']) : null) ??
        (isDark ? _map(states?['${key}Dark']) : null) ??
        _map(field[key]) ??
        _map(baseStyle?[key]) ??
        _map(states?[key]) ??
        const <String, dynamic>{};
    final style = <String, dynamic>{
      ...?baseStyle,
      ...stateStyle,
    };
    dynamic pick(String k) => style[k] ?? field[k];

    final typography = field['typography'];
    final inline = <String, dynamic>{
      if (typography is Map) ...?_map(typography),
      for (final k in const <String>[
        'color',
        'colorDark',
        'colorOnline',
        'colorOffline',
        'fontSize',
        'fontWeight',
        'letterSpacing',
      ])
        if (pick(k) != null) k: pick(k),
    };
    final radius = _number(pick('borderRadius'));
    final transform = (inline['textTransform'] ?? pick('textTransform'))
        ?.toString()
        .trim()
        .toLowerCase();
    final text = switch (transform) {
      'uppercase' => rawText.toUpperCase(),
      'lowercase' => rawText.toLowerCase(),
      _ => rawText,
    };

    return Align(
      alignment: AlignmentDirectional.centerStart,
      widthFactor: 1,
      heightFactor: 1,
      child: Container(
        padding: _edgeInsets(pick('padding')),
        decoration: BoxDecoration(
          color: _cssColor(pick('background') ?? pick('backgroundColor')),
          border: _border(pick('border')),
          borderRadius: radius == null ? null : BorderRadius.circular(radius),
        ),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _textStyle(
            context,
            typographyName: typography is String ? typography : null,
            inline: inline.isEmpty ? null : inline,
            online: online,
            fallbackColor: foreground,
          ),
        ),
      ),
    );
  }

  Widget _buildStatusField(
    BuildContext context, {
    required Map<String, dynamic> field,
    required Map<String, dynamic> device,
    required bool online,
    required Color foreground,
  }) {
    final dot = _map(field['dot']);
    final dotState = _map(dot?[online ? 'online' : 'offline']);
    final diameter = _number(dot?['diameter']);
    final radius = _number(dot?['borderRadius']);

    if (diameter == null) {
      return _schemaError(context, 'statusPill.dot.diameter');
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: diameter,
          height: diameter,
          decoration: BoxDecoration(
            color: _cssColor(dotState?['color']),
            borderRadius: BorderRadius.circular(radius ?? diameter / 2),
            boxShadow: _boxShadowList(dotState?['glow']),
          ),
        ),
        const SizedBox(width: 3),
        Flexible(
          child: Text(
            _clean(state.resolveTemplate(field['value'], device: device)),
            style: _textStyle(
              context,
              typographyName: field['typography']?.toString(),
              online: online,
              fallbackColor: foreground,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildToggleField(
    BuildContext context, {
    required Map<String, dynamic> field,
    required Map<String, dynamic> device,
    required bool online,
  }) {
    final width = _number(field['width']);
    final height = _number(field['height']);
    final radius = _number(field['borderRadius']);
    final thumb = _map(field['thumb']);
    final track = _map(field['track']);
    final thumbColors = _map(field['thumbColors']);

    // Prefer the action contract declared by the IoT UI schema. If the UI
    // field does not declare one, use the action contract returned with the
    // live device record at device.actions.onPowerToggle. This remains fully
    // server-driven: Flutter does not hardcode any URL, node id, command, or
    // model value.
    final schemaOnTap = _map(field['onTap']);
    final deviceActions = _map(device['actions']);
    final deviceOnPowerToggle = _map(deviceActions?['onPowerToggle']);
    final onTap = schemaOnTap ?? deviceOnPowerToggle;

    final thumbDiameter = _number(thumb?['diameter']);
    final offset = _number(thumb?['offset']);
    final translateXOn = _number(thumb?['translateXOn']);

    if (width == null ||
        height == null ||
        radius == null ||
        thumbDiameter == null ||
        offset == null ||
        translateXOn == null) {
      return _schemaError(
        context,
        'powerToggle width/height/borderRadius/thumb geometry',
      );
    }

    final power = state.resolveTemplate(field['bind'], device: device) == true;

    final enabledBySchema = state.resolveCondition(
      field['enabledWhen'],
      device: device,
      fallback: false,
    );

    final executable =
        onTap != null && state.canExecuteAction(onTap, device: device);
    final enabled = enabledBySchema && executable;

    logDebug(
      '[IOT_SDUI][POWER_TOGGLE] '
      'device=${device['node_id'] ?? device['id'] ?? '-'} '
      'online=$online power=$power '
      'enabledBySchema=$enabledBySchema '
      'actionSource=${schemaOnTap != null ? 'schema-field' : deviceOnPowerToggle != null ? 'device-action' : 'none'} '
      'executable=$executable enabled=$enabled',
    );

    Map<String, dynamic>? trackState;
    String thumbKey;

    if (!online) {
      trackState = _map(track?['offline']);
      thumbKey = power ? 'offlineOn' : 'offlineOff';
    } else if (power) {
      trackState = _map(track?['onlineOn']);
      thumbKey = 'onlineOn';
    } else {
      trackState = _map(track?['onlineOff']);
      thumbKey = 'onlineOff';
    }

    final toggle = SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _cssColor(trackState?['background']),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Stack(
          children: <Widget>[
            AnimatedPositioned(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              left: offset + (power ? translateXOn : 0.0),
              top: (height - thumbDiameter) / 2,
              child: Container(
                width: thumbDiameter,
                height: thumbDiameter,
                decoration: BoxDecoration(
                  color: _cssColor(thumbColors?[thumbKey]),
                  shape: BoxShape.circle,
                  boxShadow: _boxShadowList(thumb?['shadow']),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (!enabled) {
      return Opacity(opacity: 0.82, child: toggle);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () async {
        final deviceIdKey =
            (device['node_id'] ?? device['id'] ?? device.hashCode).toString();
        final now = DateTime.now().millisecondsSinceEpoch;
        final lastTap = _lastToggleTapAt[deviceIdKey] ?? 0;
        if (now - lastTap < 300 || _togglesInFlight.contains(deviceIdKey)) {
          logDebug(
            '[IOT_SDUI][POWER_TOGGLE][THROTTLED] device=$deviceIdKey '
            'inFlight=${_togglesInFlight.contains(deviceIdKey)} '
            'elapsed=${now - lastTap}ms',
          );
          return;
        }
        _lastToggleTapAt[deviceIdKey] = now;
        _togglesInFlight.add(deviceIdKey);

        final originalPower = power;
        final nextPower = !originalPower;

        logDebug(
          '[IOT_SDUI][POWER_TOGGLE][TAP] '
          'device=$deviceIdKey '
          'from=$originalPower to=$nextPower (optimistic)',
        );

        // 1. Instant Visual Feedback (0ms):
        // Immediately update in-memory device state and notify state bindings
        device['power'] = nextPower;
        state.writeBinding(field['bind'], nextPower, device);

        try {
          final result = await state.executeAction(
            onTap,
            device: device,
            event: <String, dynamic>{
              'value': nextPower,
              'toggle_state': nextPower,
              'toggle_next': nextPower,
            },
          );

          final isSuccess = state.lastError == null && result != null;
          logDebug(
            '[IOT_SDUI][POWER_TOGGLE][RESULT] '
            'device=$deviceIdKey '
            'resultType=${result?.runtimeType ?? 'null'} '
            'isSuccess=$isSuccess error=${state.lastError ?? '-'}',
          );

          if (!isSuccess) {
            if (context.mounted) {
              _rollbackToggle(context, device, field, originalPower);
            } else {
              device['power'] = originalPower;
              state.writeBinding(field['bind'], originalPower, device);
            }
          }
        } catch (error) {
          logDebug(
            '[IOT_SDUI][POWER_TOGGLE][ERROR] device=$deviceIdKey error=$error',
          );
          if (context.mounted) {
            _rollbackToggle(context, device, field, originalPower);
          } else {
            device['power'] = originalPower;
            state.writeBinding(field['bind'], originalPower, device);
          }
        } finally {
          _togglesInFlight.remove(deviceIdKey);
        }
      },
      child: toggle,
    );
  }

  void _rollbackToggle(
    BuildContext context,
    Map<String, dynamic> device,
    Map<String, dynamic> field,
    bool originalPower,
  ) {
    device['power'] = originalPower;
    state.writeBinding(field['bind'], originalPower, device);
    if (context.mounted) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Unable to change device state. Please check your connection.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  TextStyle _textStyle(
    BuildContext context, {
    String? typographyName,
    Map<String, dynamic>? inline,
    bool? online,
    Color? fallbackColor,
  }) {
    final base =
        state.typographyStyle(typographyName) ?? const <String, dynamic>{};

    final merged = <String, dynamic>{...base, if (inline != null) ...inline};

    final isDark = _isDarkMode(context);
    dynamic colorValue = isDark
        ? (merged['colorDark'] ?? merged['color'])
        : (merged['colorLight'] ?? merged['color']);
    if (online != null) {
      if (online) {
        colorValue = (isDark ? merged['colorOnlineDark'] : null) ??
            merged['colorOnline'] ??
            colorValue;
      } else {
        colorValue = (isDark ? merged['colorOfflineDark'] : null) ??
            merged['colorOffline'] ??
            colorValue;
      }
    }

    return TextStyle(
      color: _cssColor(colorValue) ??
          fallbackColor ??
          Theme.of(context).colorScheme.onSurface,
      fontSize: _number(merged['fontSize']),
      fontWeight: _fontWeight(merged['fontWeight']),
      height: _number(merged['lineHeight']),
      letterSpacing: _number(merged['letterSpacing']),
      fontFamily: _fontFamily(state.theme['fontFamily']),
    );
  }

  bool _isDarkMode(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark ||
        ThemeController.instance.isDark(context);
  }

  Map<String, dynamic>? _resolveContainerState(
    Map<String, dynamic>? container, {
    required bool online,
    required bool isDark,
  }) {
    if (container == null) return null;
    if (isDark) {
      final darkState = _map(container[online ? 'onlineDark' : 'offlineDark']);
      if (darkState != null) return darkState;
    }
    return _map(container[online ? 'online' : 'offline']);
  }

  /// In dark mode, drop a schema-baked (light-mode) text color so the text
  /// falls back to the app theme's onSurface and stays visible. The header
  /// title ships a hardcoded light-mode color and carries no dark variant.
  Map<String, dynamic>? _darkSafeInline(
    BuildContext context,
    Map<String, dynamic>? inline,
  ) {
    if (inline == null || !inline.containsKey('color')) return inline;
    if (Theme.of(context).brightness != Brightness.dark) return inline;
    return Map<String, dynamic>.from(inline)..remove('color');
  }

  int? _lineClamp(Map<String, dynamic> field) {
    final direct = _int(field['lineClamp']);
    if (direct != null) return direct;
    return _int(
      state.typographyStyle(field['typography']?.toString())?['lineClamp'],
    );
  }

  EdgeInsets _pagePadding(
    Map<String, dynamic> page, {
    Map<String, dynamic>? layout,
  }) {
    final direct = _edgeInsets(page['padding']);
    if (direct != null) return direct;
    final resolvedLayout = layout ?? _map(state.schema['layout']);
    return _edgeInsets(resolvedLayout?['pagePadding']) ?? EdgeInsets.zero;
  }

  Widget _runtimeError(BuildContext context, String message) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        message,
        style: TextStyle(
          color: _cssColor(state.theme['danger']) ??
              Theme.of(context).colorScheme.error,
          fontSize: 11,
        ),
      ),
    );
  }

  Widget _schemaError(BuildContext context, String path) {
    return SchemaIssueWidget(
      title: 'IoT schema error',
      details: [path],
    );
  }

  String _clean(dynamic value) {
    final text = value?.toString().trim() ?? '';
    return text.toUpperCase() == 'NULL' ? '' : text;
  }

  List<Widget> _horizontalGap(List<Widget> children, double gap) {
    if (children.length < 2 || gap <= 0) return children;
    final result = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) result.add(SizedBox(width: gap));
      result.add(children[i]);
    }
    return result;
  }

  List<Widget> _verticalGap(List<Widget> children, double gap) {
    if (children.length < 2 || gap <= 0) return children;
    final result = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) result.add(SizedBox(height: gap));
      result.add(children[i]);
    }
    return result;
  }

  MainAxisAlignment _mainAxis(dynamic raw) {
    switch (raw?.toString()) {
      case 'center':
        return MainAxisAlignment.center;
      case 'end':
        return MainAxisAlignment.end;
      case 'space-between':
      case 'spaceBetween':
        return MainAxisAlignment.spaceBetween;
      case 'space-around':
      case 'spaceAround':
        return MainAxisAlignment.spaceAround;
      case 'space-evenly':
      case 'spaceEvenly':
        return MainAxisAlignment.spaceEvenly;
      default:
        return MainAxisAlignment.start;
    }
  }

  CrossAxisAlignment _crossAxis(dynamic raw) {
    switch (raw?.toString()) {
      case 'center':
        return CrossAxisAlignment.center;
      case 'end':
        return CrossAxisAlignment.end;
      case 'stretch':
        return CrossAxisAlignment.stretch;
      default:
        return CrossAxisAlignment.start;
    }
  }

  EdgeInsets? _edgeInsets(dynamic raw) {
    if (raw is num) return EdgeInsets.all(raw.toDouble());
    final map = _map(raw);
    if (map == null) return null;

    final horizontal = _number(map['horizontal']);
    final vertical = _number(map['vertical']);

    return EdgeInsets.fromLTRB(
      _number(map['left']) ?? horizontal ?? 0.0,
      _number(map['top']) ?? vertical ?? 0.0,
      _number(map['right']) ?? horizontal ?? 0.0,
      _number(map['bottom']) ?? vertical ?? 0.0,
    );
  }

  Color? _cssColor(dynamic raw) {
    final text = raw?.toString().trim();
    if (text == null || text.isEmpty) return null;

    if (text.startsWith('#')) {
      var hex = text.substring(1);
      if (hex.length == 3) {
        hex = '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}';
      }
      if (hex.length == 6) hex = 'FF$hex';
      if (hex.length != 8) return null;
      final value = int.tryParse(hex, radix: 16);
      return value == null ? null : Color(value);
    }

    final match = RegExp(r'rgba?\(([^)]+)\)').firstMatch(text);
    if (match != null) {
      final parts = match.group(1)!.split(',').map((e) => e.trim()).toList();
      if (parts.length >= 3) {
        final r = int.tryParse(parts[0]);
        final g = int.tryParse(parts[1]);
        final b = int.tryParse(parts[2]);
        final a = parts.length >= 4 ? double.tryParse(parts[3]) ?? 1.0 : 1.0;
        if (r != null && g != null && b != null) {
          return Color.fromRGBO(r, g, b, a.clamp(0.0, 1.0).toDouble());
        }
      }
    }

    return null;
  }

  bool _isGreenColor(Color? color) {
    if (color == null) return false;
    final r = (color.r * 255.0).round();
    final g = (color.g * 255.0).round();
    final b = (color.b * 255.0).round();
    return g > r + 12 && g > b + 12;
  }

  Gradient? _gradient(String? raw) {
    final text = raw?.trim();
    if (text == null || text.isEmpty) return null;

    if (text.startsWith('linear-gradient(') && text.endsWith(')')) {
      final inner = _splitTopLevelArgs(
        text.substring('linear-gradient('.length, text.length - 1),
      );
      if (inner.length < 2) return null;

      var startIndex = 0;
      double angle = 180.0;
      final first = inner.first.trim().toLowerCase();
      final parsedAngle = _parseLinearAngle(first);
      if (parsedAngle != null) {
        angle = parsedAngle;
        startIndex = 1;
      }

      final stops = _parseGradientStops(inner.skip(startIndex));
      if (stops.colors.length < 2) return null;

      final radians = angle * math.pi / 180.0;
      final dx = math.sin(radians);
      final dy = -math.cos(radians);

      return LinearGradient(
        begin: Alignment(-dx, -dy),
        end: Alignment(dx, dy),
        colors: stops.colors,
        stops: stops.stops,
      );
    }

    if (text.startsWith('radial-gradient(') && text.endsWith(')')) {
      final inner = _splitTopLevelArgs(
        text.substring('radial-gradient('.length, text.length - 1),
      );
      if (inner.length < 2) return null;

      var startIndex = 0;
      var center = Alignment.center;
      final first = inner.first.trim().toLowerCase();
      if (_cssColor(_stripStopPercent(first)) == null) {
        center = _parseRadialCenter(first);
        startIndex = 1;
      }

      final stops = _parseGradientStops(inner.skip(startIndex));
      if (stops.colors.length < 2) return null;

      return RadialGradient(
        center: center,
        radius: 1.15,
        colors: stops.colors,
        stops: stops.stops,
      );
    }

    return null;
  }

  List<String> _splitTopLevelArgs(String input) {
    final result = <String>[];
    var depth = 0;
    var start = 0;
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == '(') {
        depth++;
      } else if (ch == ')') {
        if (depth > 0) depth--;
      } else if (ch == ',' && depth == 0) {
        final piece = input.substring(start, i).trim();
        if (piece.isNotEmpty) result.add(piece);
        start = i + 1;
      }
    }
    final tail = input.substring(start).trim();
    if (tail.isNotEmpty) result.add(tail);
    return result;
  }

  double? _parseLinearAngle(String token) {
    if (token.endsWith('deg')) {
      return double.tryParse(token.substring(0, token.length - 3).trim());
    }
    switch (token) {
      case 'to top':
        return 0.0;
      case 'to top right':
      case 'to right top':
        return 45.0;
      case 'to right':
        return 90.0;
      case 'to bottom right':
      case 'to right bottom':
        return 135.0;
      case 'to bottom':
        return 180.0;
      case 'to bottom left':
      case 'to left bottom':
        return 225.0;
      case 'to left':
        return 270.0;
      case 'to top left':
      case 'to left top':
        return 315.0;
      default:
        return null;
    }
  }

  Alignment _parseRadialCenter(String descriptor) {
    final atMatch = RegExp(r'\bat\s+(.+)$').firstMatch(descriptor);
    if (atMatch == null) return Alignment.center;
    final tokens = atMatch.group(1)!.trim().split(RegExp(r'\s+'));
    if (tokens.isEmpty) return Alignment.center;

    double? parseAxis(String raw, {required bool isHorizontal}) {
      if (raw.endsWith('%')) {
        final pct = double.tryParse(raw.substring(0, raw.length - 1));
        if (pct != null) return ((pct / 100.0) * 2.0 - 1.0).clamp(-1.0, 1.0);
      }
      switch (raw) {
        case 'left':
          return isHorizontal ? -1.0 : null;
        case 'right':
          return isHorizontal ? 1.0 : null;
        case 'top':
          return isHorizontal ? null : -1.0;
        case 'bottom':
          return isHorizontal ? null : 1.0;
        case 'center':
          return 0.0;
        default:
          return null;
      }
    }

    var x = 0.0;
    var y = 0.0;
    for (final tok in tokens) {
      if (tok == 'left' || tok == 'right') {
        x = parseAxis(tok, isHorizontal: true) ?? x;
      } else if (tok == 'top' || tok == 'bottom') {
        y = parseAxis(tok, isHorizontal: false) ?? y;
      } else if (tokens.length == 1) {
        x = parseAxis(tok, isHorizontal: true) ?? x;
      } else if (tok == tokens.first) {
        x = parseAxis(tok, isHorizontal: true) ?? x;
      } else {
        y = parseAxis(tok, isHorizontal: false) ?? y;
      }
    }
    return Alignment(x, y);
  }

  String _stripStopPercent(String token) {
    return token.replaceFirst(RegExp(r'\s+\d+(?:\.\d+)?%\s*$'), '').trim();
  }

  ({List<Color> colors, List<double>? stops}) _parseGradientStops(
    Iterable<String> parts,
  ) {
    final colors = <Color>[];
    final parsedStops = <double?>[];
    for (final part in parts) {
      final percentMatch =
          RegExp(r'\s+(\d+(?:\.\d+)?)%\s*$').firstMatch(part.trim());
      final colorText = percentMatch == null
          ? part.trim()
          : part.trim().substring(0, percentMatch.start).trim();
      final color = _cssColor(colorText);
      if (color == null) continue;
      colors.add(color);
      parsedStops.add(
        percentMatch == null
            ? null
            : (double.parse(percentMatch.group(1)!) / 100.0)
                .clamp(0.0, 1.0)
                .toDouble(),
      );
    }

    final hasAllStops =
        colors.length >= 2 && parsedStops.every((s) => s != null);
    return (
      colors: colors,
      stops: hasAllStops ? parsedStops.cast<double>() : null,
    );
  }

  Border? _border(dynamic raw) {
    final text = raw?.toString().trim();
    if (text == null || text.isEmpty) return null;

    final match = RegExp(
      r'(\d+(?:\.\d+)?)px\s+\w+\s+(#[0-9a-fA-F]{3,8}|rgba?\([^)]+\))',
    ).firstMatch(text);
    if (match == null) return null;

    final width = double.tryParse(match.group(1)!) ?? 0.0;
    final color = _cssColor(match.group(2));
    if (color == null) return null;

    return Border.all(color: color, width: width);
  }

  List<BoxShadow> _boxShadowList(dynamic raw) {
    final text = raw?.toString().trim();
    if (text == null || text.isEmpty || text == 'none') {
      return const <BoxShadow>[];
    }

    final match = RegExp(
      r'(-?\d+(?:\.\d+)?)px\s+'
      r'(-?\d+(?:\.\d+)?)px\s+'
      r'(\d+(?:\.\d+)?)px'
      r'(?:\s+(-?\d+(?:\.\d+)?)px)?\s+'
      r'(rgba?\([^)]+\)|#[0-9a-fA-F]{3,8})',
    ).firstMatch(text);
    if (match == null) return const <BoxShadow>[];

    final color = _cssColor(match.group(5));
    if (color == null) return const <BoxShadow>[];

    return <BoxShadow>[
      BoxShadow(
        offset: Offset(
          double.tryParse(match.group(1)!) ?? 0.0,
          double.tryParse(match.group(2)!) ?? 0.0,
        ),
        blurRadius: double.tryParse(match.group(3)!) ?? 0.0,
        spreadRadius: double.tryParse(match.group(4) ?? '') ?? 0.0,
        color: color,
      ),
    ];
  }

  double? _grayscale(String? raw) {
    if (raw == null) return null;
    final match = RegExp(r'grayscale\(([\d.]+)\)').firstMatch(raw);
    return match == null ? null : double.tryParse(match.group(1)!);
  }

  List<double> _grayscaleMatrix(double amount) {
    final a = amount.clamp(0.0, 1.0).toDouble();
    final inv = 1.0 - a;
    return <double>[
      0.2126 + 0.7874 * inv,
      0.7152 - 0.7152 * inv,
      0.0722 - 0.0722 * inv,
      0,
      0,
      0.2126 - 0.2126 * inv,
      0.7152 + 0.2848 * inv,
      0.0722 - 0.0722 * inv,
      0,
      0,
      0.2126 - 0.2126 * inv,
      0.7152 - 0.7152 * inv,
      0.0722 + 0.9278 * inv,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ];
  }

  BoxFit _boxFit(String? raw) {
    switch (raw) {
      case 'cover':
        return BoxFit.cover;
      case 'fill':
        return BoxFit.fill;
      case 'fitWidth':
        return BoxFit.fitWidth;
      case 'fitHeight':
        return BoxFit.fitHeight;
      case 'scaleDown':
        return BoxFit.scaleDown;
      default:
        return BoxFit.contain;
    }
  }

  FontWeight? _fontWeight(dynamic raw) {
    final value = _int(raw);
    if (value == null) return null;
    if (value >= 900) return FontWeight.w900;
    if (value >= 800) return FontWeight.w800;
    if (value >= 700) return FontWeight.w700;
    if (value >= 600) return FontWeight.w600;
    if (value >= 500) return FontWeight.w500;
    if (value >= 400) return FontWeight.w400;
    if (value >= 300) return FontWeight.w300;
    if (value >= 200) return FontWeight.w200;
    return FontWeight.w100;
  }

  String? _fontFamily(dynamic raw) {
    final text = raw?.toString().trim();
    if (text == null || text.isEmpty) return null;
    return text.split(',').first.trim().replaceAll('"', '').replaceAll("'", '');
  }

  Map<String, dynamic>? _findComponentByType(
    dynamic value,
    String type, {
    int depth = 0,
  }) {
    if (value == null || depth > 12) return null;

    if (value is List) {
      for (final item in value) {
        final found = _findComponentByType(item, type, depth: depth + 1);
        if (found != null) return found;
      }
      return null;
    }

    final map = _map(value);
    if (map == null) return null;

    if (map['type']?.toString() == type) {
      return map;
    }

    // Search wrapper/schema/component structures dynamically instead of
    // assuming a particular schema version or nesting level.
    for (final child in map.values) {
      if (child is Map || child is List) {
        final found = _findComponentByType(child, type, depth: depth + 1);
        if (found != null) return found;
      }
    }

    return null;
  }

  Map<String, dynamic>? _findMapByKey(
    dynamic value,
    String key, {
    int depth = 0,
  }) {
    if (value == null || depth > 12) return null;

    if (value is List) {
      for (final item in value) {
        final found = _findMapByKey(item, key, depth: depth + 1);
        if (found != null) return found;
      }
      return null;
    }

    final map = _map(value);
    if (map == null) return null;

    final direct = _map(map[key]);
    if (direct != null) return direct;

    for (final child in map.values) {
      if (child is Map || child is List) {
        final found = _findMapByKey(child, key, depth: depth + 1);
        if (found != null) return found;
      }
    }

    return null;
  }

  Map<String, dynamic>? _findNamedGridLayout(dynamic value, {int depth = 0}) {
    if (value == null || depth > 12) return null;

    if (value is List) {
      for (final item in value) {
        final found = _findNamedGridLayout(item, depth: depth + 1);
        if (found != null) return found;
      }
      return null;
    }

    final map = _map(value);
    if (map == null) return null;

    final candidate = _map(map['grid']);
    if (candidate != null &&
        (_int(candidate['columns']) != null ||
            _number(candidate['gap']) != null)) {
      return candidate;
    }

    for (final child in map.values) {
      if (child is Map || child is List) {
        final found = _findNamedGridLayout(child, depth: depth + 1);
        if (found != null) return found;
      }
    }

    return null;
  }

  Map<String, dynamic>? _map(dynamic value) {
    if (value is Map) {
      return Map<String, dynamic>.from(value.cast<dynamic, dynamic>());
    }
    return null;
  }

  double? _number(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  int? _int(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }
}

class _IotSearchBarWidget extends StatefulWidget {
  const _IotSearchBarWidget({
    required this.state,
    required this.searchConfig,
    required this.icons,
  });

  final IotSduiState state;
  final Map<String, dynamic> searchConfig;
  final IotSchemaIcon icons;

  @override
  State<_IotSearchBarWidget> createState() => _IotSearchBarWidgetState();
}

class _IotSearchBarWidgetState extends State<_IotSearchBarWidget> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.state.searchQuery);
    _focusNode = FocusNode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(covariant _IotSearchBarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.state.searchQuery != _controller.text) {
      _controller.text = widget.state.searchQuery;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final placeholder =
        widget.searchConfig['placeholder']?.toString() ?? 'Search devices';
    final hasText = widget.state.searchQuery.isNotEmpty;

    return Container(
      height: 46,
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          widget.icons.buildNamed(
            context,
            name: 'search',
            width: 18,
            height: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              textInputAction: TextInputAction.search,
              style: TextStyle(
                fontSize: 14,
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                hintText: placeholder,
                hintStyle: TextStyle(
                  fontSize: 14,
                  color:
                      theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                  fontWeight: FontWeight.w400,
                ),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onChanged: (val) {
                widget.state.setSearchQuery(val);
              },
            ),
          ),
          if (hasText)
            IconButton(
              icon: Icon(
                Icons.cancel_rounded,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              splashRadius: 16,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: () {
                _controller.clear();
                widget.state.clearSearchQuery();
              },
            ),
        ],
      ),
    );
  }
}

class _VoiceAssistantSheetBody extends StatefulWidget {
  const _VoiceAssistantSheetBody({
    required this.state,
    required this.items,
    required this.isAlexaManagedItem,
    required this.isGoogleManagedItem,
    required this.onOpenExternalUrl,
    required this.cssColor,
    required this.asNumber,
    required this.asMap,
    required this.buildHeroIcon,
    required this.buildRowIcon,
    required this.sheetBg,
    required this.sheetIsDark,
    required this.sheetRadius,
    required this.titleColor,
    required this.subtitleColor,
    required this.footerColor,
    required this.accentColor,
    required this.title,
    required this.subtitle,
    required this.footer,
    required this.defaultStatus,
    required this.defaultActionLabel,
    required this.defaultActionStyle,
  });

  final IotSduiState state;
  final List<Map<String, dynamic>> items;
  final bool Function(Map<String, dynamic> item) isAlexaManagedItem;
  final bool Function(Map<String, dynamic> item) isGoogleManagedItem;
  final Future<void> Function(String url) onOpenExternalUrl;
  final Color? Function(dynamic value) cssColor;
  final double? Function(dynamic value) asNumber;
  final Map<String, dynamic>? Function(dynamic value) asMap;
  final Widget Function()? buildHeroIcon;
  final Widget Function(String iconName) buildRowIcon;
  final Color sheetBg;
  final bool sheetIsDark;
  final double sheetRadius;
  final Color titleColor;
  final Color subtitleColor;
  final Color footerColor;
  final Color accentColor;
  final String title;
  final String subtitle;
  final String footer;
  final String defaultStatus;
  final String defaultActionLabel;
  final Map<String, dynamic> defaultActionStyle;

  @override
  State<_VoiceAssistantSheetBody> createState() =>
      _VoiceAssistantSheetBodyState();
}

class _VoiceAssistantSheetBodyState extends State<_VoiceAssistantSheetBody>
    with WidgetsBindingObserver {
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    for (final item in widget.items) {
      if (widget.isAlexaManagedItem(item)) {
        final onTap = widget.asMap(item['onTap']);
        final statusUrl =
            (item['statusUrl'] ?? onTap?['statusUrl'])?.toString().trim();
        scheduleMicrotask(() {
          if (!mounted) return;
          widget.state.refreshAlexaLinkStatus(
            statusUrl:
                (statusUrl != null && statusUrl.isNotEmpty) ? statusUrl : null,
          );
        });
        break;
      }
    }
    final google = _firstGoogleItem();
    if (google != null) {
      scheduleMicrotask(() {
        if (mounted) _refreshGoogleFor(google);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning from the Google Home app / deep link: re-read status (the
    // server is the source of truth; no redirect comes back to us).
    if (state == AppLifecycleState.resumed) {
      final google = _firstGoogleItem();
      if (google != null && mounted) _refreshGoogleFor(google);
    }
  }

  Map<String, dynamic>? _firstGoogleItem() {
    for (final item in widget.items) {
      if (widget.isGoogleManagedItem(item)) return item;
    }
    return null;
  }

  void _refreshGoogleFor(Map<String, dynamic> item) {
    final config = GoogleLinkConfig.fromItem(item);
    widget.state.refreshGoogleLinkStatus(
      statusUrl: config.statusUrl,
      authScheme: config.authScheme,
      statusBindings: config.statusBindings,
    );
  }

  /// After opening the link / relink deep link, SYNC can land a moment late,
  /// so re-read status a few times (resume-refresh already covers most cases).
  void _scheduleGoogleRetries(Map<String, dynamic> item) {
    for (final delay in const <Duration>[
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 10),
    ]) {
      Future<void>.delayed(delay, () {
        if (mounted) _refreshGoogleFor(item);
      });
    }
  }

  Future<void> _handleGoogleAction(
    BuildContext context,
    Map<String, dynamic> item,
  ) async {
    // Transient error state: the button is a Retry → just re-read status.
    if (widget.state.isGoogleStatusUnavailable) {
      _refreshGoogleFor(item);
      return;
    }
    final config = GoogleLinkConfig.fromItem(item);
    final status = widget.state.googleLinkStatus;
    if (status == GoogleLinkStatus.connected) {
      // Manage: open the Google Home app by `manage.package` first (Android),
      // otherwise `manage.fallbackUrl`. Status refreshes on resume.
      final pkg = config.managePackage;
      if (pkg != null &&
          await GoogleLinkService.instance.openAppByPackage(pkg)) {
        return;
      }
      await widget
          .onOpenExternalUrl(config.manageUrl ?? GoogleLinkService.manageUrl);
      return;
    }
    // NOT_LINKED / RELINK_REQUIRED / UNKNOWN: open the (same) link deep link.
    final linkUrl = config.linkUrl ?? GoogleLinkService.linkDeepLink;
    // 1. Hand the deep link straight to the installed Google Home app
    //    (Android, explicit package), so it isn't routed to a browser even when
    //    app-link verification is off (e.g. Vivo FunTouch).
    // 2. Else let Android pick a verified non-browser app
    //    (externalNonBrowserApplication) so Chrome can't take it.
    // 3. Only when no app handles it (Google Home not installed): open the
    //    schema's fallbackUrl in the browser.
    final linkPkg = config.linkPackage;
    var opened = linkPkg != null &&
        await GoogleLinkService.instance.openUrlInPackage(linkUrl, linkPkg);
    if (!opened) {
      opened = await GoogleLinkService.instance.openInNonBrowserApp(linkUrl);
    }
    if (!opened) {
      await widget.onOpenExternalUrl(
        config.manageUrl ?? GoogleLinkService.manageUrl,
      );
    }
    _scheduleGoogleRetries(item);
  }

  Future<void> _handleAlexaAction(
    BuildContext context,
    Map<String, dynamic> item,
  ) async {
    final onTap = widget.asMap(item['onTap']);
    final statusUrl = _nonEmpty(item['statusUrl'] ?? onTap?['statusUrl']);
    final linkUrl = _nonEmpty(
      item['linkUrl'] ?? onTap?['linkUrl'] ?? onTap?['url'] ?? item['url'],
    );
    final unlinkUrl = _nonEmpty(item['unlinkUrl'] ?? onTap?['unlinkUrl']);

    if (widget.state.alexaLinkStatus == AlexaLinkStatus.linked) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(item['confirmTitle']?.toString() ?? 'Unlink Alexa?'),
          content: Text(
            item['confirmMessage']?.toString() ??
                'This will disconnect your Alexa account.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Unlink'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final ok = await widget.state.unlinkAlexaAccount(
        unlinkUrl: unlinkUrl,
        statusUrl: statusUrl,
      );
      if (!mounted) return;
      setState(() {
        _statusMessage =
            ok ? 'Alexa account unlinked' : 'Failed to unlink Alexa account';
      });
      return;
    }

    final outcome = await widget.state.startAlexaLinking(
      linkUrl: linkUrl,
      statusUrl: statusUrl,
    );
    if (!mounted) return;
    final linked = outcome.linked &&
        widget.state.alexaLinkStatus == AlexaLinkStatus.linked;
    setState(() {
      if (linked) {
        _statusMessage = 'Alexa account linked';
      } else if (outcome.errorMessage != null &&
          outcome.errorMessage!.isNotEmpty) {
        _statusMessage = outcome.errorMessage;
      } else if (!outcome.cancelled) {
        _statusMessage = 'Alexa linking not completed';
      }
    });
  }

  String? _nonEmpty(dynamic value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        return Container(
          decoration: BoxDecoration(
            color: widget.sheetBg,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(widget.sheetRadius),
            ),
            border: Border(
              top: BorderSide(
                color: Colors.white.withValues(
                  alpha: widget.sheetIsDark ? 0.08 : 0.12,
                ),
              ),
            ),
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: widget.subtitleColor.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Close',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: Icon(
                            Icons.close,
                            size: 20,
                            color: widget.subtitleColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (widget.buildHeroIcon != null) ...<Widget>[
                    const SizedBox(height: 4),
                    Center(
                      child: Container(
                        width: 56,
                        height: 56,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: widget.accentColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: widget.accentColor.withValues(alpha: 0.28),
                          ),
                        ),
                        child: widget.buildHeroIcon!(),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  Text(
                    widget.title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: widget.titleColor,
                    ),
                  ),
                  if (widget.subtitle.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      widget.subtitle,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.4,
                        color: widget.subtitleColor,
                      ),
                    ),
                  ],
                  if (_statusMessage != null &&
                      _statusMessage!.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: widget.accentColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _statusMessage!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: widget.titleColor,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  for (var i = 0; i < widget.items.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(height: 10),
                    _buildRow(context, widget.items[i]),
                  ],
                  if (widget.footer.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 18),
                    Text(
                      widget.footer,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: widget.footerColor,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRow(BuildContext sheetContext, Map<String, dynamic> item) {
    final rowBg = widget.cssColor(
          widget.sheetIsDark
              ? (item['backgroundDark'] ?? item['background'])
              : (item['background'] ?? item['backgroundDark']),
        ) ??
        (widget.sheetIsDark
            ? const Color(0xFF1E293B)
            : const Color(0xFFF1F5F9));
    final labelColor = widget.cssColor(
          widget.sheetIsDark
              ? (item['labelColorDark'] ?? item['labelColor'])
              : (item['labelColor'] ?? item['labelColorDark']),
        ) ??
        widget.titleColor;

    final isAlexaManaged = widget.isAlexaManagedItem(item);
    final isGoogleManaged = widget.isGoogleManagedItem(item);
    final isLinked = isAlexaManaged &&
        widget.state.alexaLinkStatus == AlexaLinkStatus.linked;
    final googleStatus = widget.state.googleLinkStatus;
    final googleUnavailable =
        isGoogleManaged && widget.state.isGoogleStatusUnavailable;
    final isBusy = (isAlexaManaged && widget.state.isAlexaBusy) ||
        (isGoogleManaged && widget.state.isGoogleBusy);

    String? override(String key) => item[key]?.toString().trim();

    final iconName = item['icon']?.toString().trim() ?? '';
    final label = item['label']?.toString().trim() ?? '';
    String statusLabel;
    String actionLabel;
    if (isAlexaManaged) {
      statusLabel = isBusy
          ? 'Checking...'
          : (isLinked
              ? (override('linkedStatusLabel') ?? 'Linked')
              : (override('statusLabel') ?? widget.defaultStatus));
      actionLabel = isLinked
          ? (override('unlinkLabel') ?? 'Unlink')
          : (override('actionLabel') ?? widget.defaultActionLabel);
    } else if (isGoogleManaged) {
      // Labels: flat item keys first, then the schema's `labels{}` block
      // (googleAccountLink contract), then the built-in fallbacks.
      final g = GoogleLinkConfig.fromItem(item);
      String? flat(String key) {
        final v = override(key);
        return (v == null || v.isEmpty) ? null : v;
      }

      if (isBusy) {
        statusLabel = g.label('loading') ?? 'Checking...';
      } else if (googleUnavailable) {
        statusLabel = override('unavailableLabel') ?? 'Status unavailable';
      } else {
        switch (googleStatus) {
          case GoogleLinkStatus.connected:
            statusLabel = flat('connectedStatusLabel') ??
                g.label('linked') ??
                'Connected';
            break;
          case GoogleLinkStatus.relinkRequired:
            statusLabel = flat('relinkStatusLabel') ??
                g.label('relinkRequired') ??
                'Connection needs attention';
            break;
          case GoogleLinkStatus.notLinked:
            statusLabel = flat('statusLabel') ??
                g.label('notLinked') ??
                'Not connected';
            break;
          case GoogleLinkStatus.unknown:
            statusLabel = override('statusLabel') ?? widget.defaultStatus;
            break;
        }
      }
      if (googleUnavailable) {
        actionLabel = override('retryLabel') ?? 'Retry';
      } else if (googleStatus == GoogleLinkStatus.connected) {
        actionLabel = flat('manageLabel') ??
            g.label('manage') ??
            'Manage in Google Home';
      } else if (googleStatus == GoogleLinkStatus.relinkRequired) {
        actionLabel =
            flat('relinkLabel') ?? g.label('relink') ?? 'Relink with Google';
      } else {
        actionLabel =
            flat('actionLabel') ?? g.label('link') ?? 'Link Google Home';
      }
    } else {
      statusLabel = override('statusLabel') ?? widget.defaultStatus;
      actionLabel = override('actionLabel') ?? widget.defaultActionLabel;
    }

    final actionStyle =
        widget.asMap(item['actionStyle']) ?? widget.defaultActionStyle;
    final variant =
        actionStyle['variant']?.toString().trim().toLowerCase() ?? 'outline';
    final btnColor =
        widget.cssColor(actionStyle['color']) ?? const Color(0xFF34D399);
    final btnBorderColor = widget.cssColor(actionStyle['borderColor']) ??
        btnColor.withValues(alpha: 0.55);
    final btnRadius = widget.asNumber(actionStyle['borderRadius']) ?? 12.0;

    final onTap = widget.asMap(item['onTap']);
    final url = (onTap?['url'] ?? item['url'])?.toString().trim() ?? '';

    void handleTap() {
      if (isAlexaManaged) {
        if (!isBusy) {
          _handleAlexaAction(sheetContext, item);
        }
        return;
      }
      if (isGoogleManaged) {
        // Keep the sheet open: status refreshes on resume from Google Home.
        if (!isBusy) {
          _handleGoogleAction(sheetContext, item);
        }
        return;
      }
      if (url.isNotEmpty) {
        Navigator.of(sheetContext).pop();
        widget.onOpenExternalUrl(url);
        return;
      }
      if (onTap != null && widget.state.canExecuteAction(onTap)) {
        Navigator.of(sheetContext).pop();
        widget.state.executeAction(onTap);
      }
    }

    final Widget buttonChild = isBusy
        ? SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(btnColor),
            ),
          )
        : Text(actionLabel);

    final actionButton = variant == 'filled'
        ? FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: btnColor,
              foregroundColor:
                  widget.sheetIsDark ? const Color(0xFF0F172A) : Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(btnRadius),
              ),
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            onPressed: isBusy ? null : handleTap,
            child: buttonChild,
          )
        : OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: btnColor,
              side: BorderSide(color: btnBorderColor, width: 1.2),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(btnRadius),
              ),
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            onPressed: isBusy ? null : handleTap,
            child: buttonChild,
          );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: BoxDecoration(
        color: rowBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color:
              Colors.white.withValues(alpha: widget.sheetIsDark ? 0.08 : 0.06),
        ),
      ),
      child: Row(
        children: <Widget>[
          if (iconName.isNotEmpty) ...<Widget>[
            widget.buildRowIcon(iconName),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: labelColor,
                  ),
                ),
                if (statusLabel.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: widget.subtitleColor,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          actionButton,
        ],
      ),
    );
  }
}

/// Picker for a dual device: one card per paired model, drawn with the same
/// schema `deviceGrid.card` as My Devices. Screen text and layout come from
/// `schemaContract.interactions.dualDevices.screen` when the server sends it
/// (eyebrow, title, subtitle, topBar, layout columns / gap / padding /
/// responsiveLayout, card, hideFields); otherwise the My Devices grid values
/// are used. Tapping a card opens that model through the normal card tap ->
/// [IotSduiState.openDevice]. Model status follows live node updates.
class _IotDualDevicePickerPage extends StatefulWidget {
  const _IotDualDevicePickerPage({
    required this.renderer,
    required this.grid,
    required this.parent,
  });

  final IotSduiRenderer renderer;
  final Map<String, dynamic> grid;
  final Map<String, dynamic> parent;

  @override
  State<_IotDualDevicePickerPage> createState() =>
      _IotDualDevicePickerPageState();
}

class _IotDualDevicePickerPageState extends State<_IotDualDevicePickerPage> {
  late final List<Map<String, dynamic>> _components;

  IotSduiState get _state => widget.renderer.state;
  Map<String, dynamic> get _screen =>
      _state.dualDevicesScreen ?? const <String, dynamic>{};

  @override
  void initState() {
    super.initState();
    final hidden = _hiddenFields();
    // Built once so power-toggle writes on a component card persist.
    _components = _state
        .dualComponentsOf(widget.parent)
        .map((c) => _state.dualComponentDevice(widget.parent, c))
        .map((d) => hidden.isEmpty
            ? d
            : (d..[IotSduiRenderer.hiddenCardFieldsKey] = hidden))
        .toList();
  }

  Set<String> _hiddenFields() {
    final screen = _screen;
    final raw = screen['hideFields'] ??
        widget.renderer._map(screen['card'])?['hideFields'] ??
        widget.renderer._map(screen['layout'])?['hideFields'];
    if (raw is! List) return const <String>{};
    return raw
        .map((e) => e?.toString().trim() ?? '')
        .where((e) => e.isNotEmpty)
        .toSet();
  }

  String _text(dynamic template) {
    if (template == null) return '';
    final v = _state.resolveTemplate(template, device: widget.parent);
    final t = v?.toString().trim() ?? '';
    return t == 'null' ? '' : t;
  }

  String get _fallbackTitle {
    for (final key in const <String>[
      'product_name',
      'name',
      'model_name',
      'modelName',
    ]) {
      final v = widget.parent[key]?.toString().trim() ?? '';
      if (v.isNotEmpty && v != 'null') return v;
    }
    return '';
  }

  /// Card definition: screen.card when it is a full card map, else My Devices.
  Map<String, dynamic> get _cardGrid {
    final card = widget.renderer._map(_screen['card']);
    if (card != null && (card['zones'] is List || card['fields'] is Map)) {
      return <String, dynamic>{...widget.grid, 'card': card};
    }
    return widget.grid;
  }

  /// Padding from a number, {top,right,bottom,left} map or CSS shorthand
  /// string ("12 12 16 12" / "12/12/16/12").
  EdgeInsets? _padding(dynamic raw) {
    if (raw is String) {
      final nums = raw
          .split(RegExp(r'[\s/,]+'))
          .map((e) => double.tryParse(e.replaceAll('px', '')))
          .whereType<double>()
          .toList();
      switch (nums.length) {
        case 1:
          return EdgeInsets.all(nums[0]);
        case 2:
          return EdgeInsets.symmetric(vertical: nums[0], horizontal: nums[1]);
        case 3:
          return EdgeInsets.fromLTRB(nums[1], nums[0], nums[1], nums[2]);
        case 4:
          return EdgeInsets.fromLTRB(nums[3], nums[0], nums[1], nums[2]);
      }
      return null;
    }
    return widget.renderer._edgeInsets(raw);
  }

  /// Applies live online / power for each model's own node id.
  void _applyLiveStatus() {
    for (final comp in _components) {
      final live =
          _state.liveStatusForNode(comp['node_id']?.toString() ?? '');
      if (live == null) continue;
      final online = live['online'];
      if (online != null && comp['online'] != online) {
        comp['online'] = online;
        final label = _state.dualStatusLabel(online, widget.parent);
        if (label != null) comp['status'] = label;
      }
      final power = live['power'];
      if (power != null) comp['power'] = power;
    }
  }

  TextStyle? _style(
    BuildContext context,
    String key,
    TextStyle? fallback,
  ) {
    final typography = widget.renderer._map(_screen['typography']);
    final raw = typography?[key] ?? _screen['${key}Typography'];
    if (raw == null) return fallback;
    return widget.renderer._textStyle(
      context,
      typographyName: raw is String ? raw : null,
      inline: raw is Map ? widget.renderer._map(raw) : null,
      fallbackColor: fallback?.color,
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.renderer;
    final screen = _screen;
    final topBar = r._map(screen['topBar']) ?? const <String, dynamic>{};
    final layout = r._map(screen['layout']) ?? const <String, dynamic>{};
    final theme = Theme.of(context);

    final title = _text(topBar['title'] ?? screen['title']).isNotEmpty
        ? _text(topBar['title'] ?? screen['title'])
        : _fallbackTitle;
    final eyebrow = _text(topBar['eyebrow'] ?? screen['eyebrow']);
    final subtitle = _text(screen['subtitle']);
    final showBack = topBar['showBack'] != false;

    final size = MediaQuery.sizeOf(context);
    final orientation = size.width > size.height ? 'landscape' : 'portrait';
    final runtime = SchemaRuntime(_state.schema);
    Map<String, dynamic> resolve(Map<String, dynamic> m) =>
        runtime.resolveResponsiveMap(
          m,
          size.width,
          logicalHeight: size.height,
          orientation: orientation,
        );
    final layoutResponsive =
        layout.containsKey('responsiveLayout') ? resolve(layout) : null;
    final gridResponsive = resolve(widget.grid);
    final gridHasResponsive = widget.grid.containsKey('responsiveLayout');

    final columns = (r._int(layoutResponsive?['columns']) ??
            (gridHasResponsive ? r._int(gridResponsive['columns']) : null) ??
            r._int(layout['columns']) ??
            r._int(widget.grid['columns']) ??
            1)
        .clamp(1, math.max(1, _components.length))
        .toInt();
    final gap = r._number(layoutResponsive?['gap']) ??
        r._number(layout['gap']) ??
        r._number(gridResponsive['gap']) ??
        r._number(widget.grid['gap']) ??
        r._number(_state.theme['gridGap']) ??
        0.0;
    final padding = _padding(layout['padding'] ?? screen['padding']) ??
        EdgeInsets.all(gap);
    final cardGrid = _cardGrid;

    // Same header as My Devices (page.header: style, search, voice and
    // actions), with the dual screen's own topBar text and back button. A
    // schema without page.header keeps the previous app bar.
    final pageHeader = r._map(_state.page['header']);
    final useSharedHeader = pageHeader != null;
    final screenContext = Map<String, dynamic>.from(screen)
      ..putIfAbsent('id', () => IotSduiState.dualDevicesKey);

    Widget sharedHeader(BuildContext context) {
      final header = Map<String, dynamic>.from(pageHeader!)
        ..remove('subtitleBind');
      void put(String key, String value) {
        if (value.isEmpty) {
          header.remove(key);
        } else {
          header[key] = value;
        }
      }

      put('eyebrow', eyebrow);
      put('title', title);
      put('subtitle', subtitle);
      // topBar.showAdd false: no add slot (header action / avatar).
      if (topBar['showAdd'] == false) {
        header
          ..remove('action')
          ..remove('avatar');
      }
      return r._buildHeaderFor(
        context,
        header,
        screen: screenContext,
        back: showBack
            ? BackButton(onPressed: () => Navigator.of(context).maybePop())
            : null,
        backAlign: topBar['backAlign']?.toString(),
      );
    }

    return Scaffold(
      appBar: useSharedHeader
          ? null
          : AppBar(
              automaticallyImplyLeading: showBack,
              title: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (eyebrow.isNotEmpty)
                    Text(
                      eyebrow,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _style(
                          context, 'eyebrow', theme.textTheme.labelSmall),
                    ),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _style(context, 'title', null),
                  ),
                ],
              ),
            ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[
            _state,
            EfactorCloudService.instance.liveNodes,
          ]),
          builder: (context, _) {
            final children = <Widget>[
              if (useSharedHeader)
                Padding(
                  padding: EdgeInsets.only(bottom: gap),
                  child: sharedHeader(context),
                ),
            ];
            if (_components.isEmpty) {
              final emptyText = _text(screen['emptyText']);
              children.add(emptyText.isNotEmpty
                  ? Text(emptyText, style: theme.textTheme.bodyMedium)
                  : r._schemaError(context, 'dual_components'));
              return ListView(padding: padding, children: children);
            }
            _applyLiveStatus();
            if (!useSharedHeader && subtitle.isNotEmpty) {
              children.add(Padding(
                padding: EdgeInsets.only(bottom: gap),
                child: Text(
                  subtitle,
                  style:
                      _style(context, 'subtitle', theme.textTheme.bodyMedium),
                ),
              ));
            }
            // Optional summary card: schema dualDevices.screen.summaryCard, in
            // the My Devices summaryCard format. Extra bindings for it:
            // screen.summary.total / online / offline (this page's models)
            // and device.* (the dual device). Not sent: nothing is drawn.
            final summaryCard = r._map(screen['summaryCard']);
            if (summaryCard != null) {
              final online =
                  _components.where((c) => c['online'] == true).length;
              final summaryScreen = <String, dynamic>{
                ...screenContext,
                'summary': <String, dynamic>{
                  'total': _components.length,
                  'online': online,
                  'offline': _components.length - online,
                },
              };
              children.add(_state.withScreen(
                summaryScreen,
                () => r._buildSummaryCard(
                  context,
                  summaryCard,
                  device: widget.parent,
                ),
              ));
            }
            // Header search filters the model cards the same way it filters
            // My Devices.
            final visible = useSharedHeader
                ? _state.filterBySearch(_components)
                : _components;
            for (var i = 0; i < visible.length; i += columns) {
              final cells = <Widget>[];
              for (var c = 0; c < columns; c++) {
                if (c > 0) cells.add(SizedBox(width: gap));
                final index = i + c;
                cells.add(Expanded(
                  child: index < visible.length
                      ? KeyedSubtree(
                          key: ValueKey(
                              'iot-dual-component-${visible[index]['node_id']}'),
                          child: r._buildDeviceCard(
                              context, cardGrid, visible[index]),
                        )
                      : const SizedBox.shrink(),
                ));
              }
              children.add(Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : gap),
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: cells,
                  ),
                ),
              ));
            }
            return ListView(padding: padding, children: children);
          },
        ),
      ),
    );
  }
}
