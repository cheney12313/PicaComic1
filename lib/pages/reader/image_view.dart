part of pica_reader;

extension ScrollExtension on ScrollController {
  static double? futurePosition;

  void smoothTo(double value) {
    futurePosition ??= position.pixels;
    futurePosition = futurePosition! + value * 1.2;
    futurePosition = futurePosition!
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    animateTo(futurePosition!,
        duration: const Duration(milliseconds: 200), curve: Curves.linear);
  }
}

const Set<PointerDeviceKind> _kTouchLikeDeviceTypes = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.mouse,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown
};


extension ImageExt on ComicReadingPage {
  /// build comic image
  Widget buildComicView(
      ComicReadingPageLogic logic, BuildContext context, String target) {
    ScrollExtension.futurePosition = null;
    Widget buildType4() {
      return ScrollablePositionedList.builder(
        itemScrollController: logic.itemScrollController,
        itemPositionsListener: logic.itemScrollListener,
        itemCount: logic.urls.length,
        addSemanticIndexes: false,
        scrollController: logic.scrollController,
        scrollBehavior: const MaterialScrollBehavior()
            .copyWith(scrollbars: false, dragDevices: _kTouchLikeDeviceTypes),
        physics: (logic.noScroll || logic.isCtrlPressed || logic.mouseScroll)
            ? const NeverScrollableScrollPhysics()
            : const ClampingScrollPhysics(),
        itemBuilder: (context, index) {
          double width = MediaQuery.of(context).size.width;
          double height = MediaQuery.of(context).size.height;

          double imageWidth = width;

          if (height / width < 1.2 && appdata.settings[43] == "1") {
            imageWidth = height / 1.2;
          }

          precacheComicImage(logic, context, index + 1, target);

          ImageProvider image = createImageProvider(type, logic, index, target);
          final isLandscape = width > height;
          return ComicImage(
            filterQuality: FilterQuality.medium,
            image: image,
            width: imageWidth,
            height: imageWidth * 1.2,
            fit: BoxFit.cover,
            translating: logic.isTranslated(index),
            translationPageKey: logic.data.translationKey(logic.order, index),
            autoBackground: appdata.appSettings.useAutoBackground,
            initialBackground: logic.autoBackgrounds['${logic.order}_$index'],
            onImageDecoded: (decoded) => logic.computeAutoBackgroundForImage(
              index,
              decoded,
              isLandscape: isLandscape,
            ),
          );
        },
      );
    }

    const transparentDecoration = BoxDecoration(color: Colors.transparent);

    Widget wrapWithAutoBackground(Widget child) {
      return StateBuilder<ComicReadingPageLogic>(
        id: "AutoBg",
        builder: (logic) => AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          decoration: readerBackgroundDecoration(context, logic),
          child: child,
        ),
      );
    }

    Widget buildType123() {
      return wrapWithAutoBackground(PhotoViewGallery.builder(
        backgroundDecoration: transparentDecoration,
        key: Key(logic.readingMethod.index.toString()),
        reverse: appdata.readingMethod == "2",
        scrollDirection:
            appdata.readingMethod != "3" ? Axis.horizontal : Axis.vertical,
        itemCount: logic.urls.length + 2,
        builder: (BuildContext context, int index) {
          ImageProvider? imageProvider;
          if (index != 0 && index != logic.urls.length + 1) {
            imageProvider = createImageProvider(type, logic, index - 1, target);
            if (appdata.appSettings.useAutoBackground) {
              logic.resolveAutoBackground(index - 1, imageProvider, context);
            }
          } else {
            return PhotoViewGalleryPageOptions.customChild(
                scaleStateController: PhotoViewScaleStateController(),
                child: const SizedBox(),);
          }

          precacheComicImage(logic, context, index, target);

          BoxFit getFit() {
            switch (appdata.settings[41]) {
              case "1":
                return BoxFit.fitWidth;
              case "2":
                return BoxFit.fitHeight;
              default:
                return BoxFit.contain;
            }
          }

          logic.photoViewControllers[index] ??= PhotoViewController();

          if (appdata.appSettings.useAutoBackground) {
            final pageIdx = index - 1;
            final size = MediaQuery.sizeOf(context);
            return PhotoViewGalleryPageOptions.customChild(
              controller: logic.photoViewControllers[index],
              heroAttributes:
                  PhotoViewHeroAttributes(tag: "$index/${logic.urls.length}"),
              child: ComicImage(
                key: ValueKey('${logic.order}_$pageIdx'),
                image: imageProvider,
                fit: getFit(),
                filterQuality: FilterQuality.medium,
                fillParent: true,
                autoBackground: true,
                initialBackground:
                    logic.autoBackgrounds['${logic.order}_$pageIdx'],
                translating: logic.isTranslated(pageIdx),
                translationPageKey:
                    logic.data.translationKey(logic.order, pageIdx),
                onImageDecoded: (decoded) => logic.computeAutoBackgroundForImage(
                  pageIdx,
                  decoded,
                  isLandscape: size.width > size.height,
                ),
              ),
            );
          }

          return PhotoViewGalleryPageOptions(
            filterQuality: FilterQuality.medium,
            imageProvider: imageProvider,
            fit: getFit(),
            controller: logic.photoViewControllers[index],
            errorBuilder: (_, error, s, retry) {
              return Center(
                child: SizedBox(
                  height: 300,
                  width: 400,
                  child: Column(
                    children: [
                      Expanded(
                        child: Center(
                          child: Text(
                            error.toString(),
                            style: TextStyle(color: appdata.appSettings.useDarkBackground ? Colors.white : null),
                            maxLines: 3,
                          ),
                        ),
                      ),
                      const SizedBox(
                        height: 4,
                      ),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Listener(
                          onPointerDown: (details) {
                            TapController.ignoreNextTap = true;
                            retry();
                          },
                          child: const SizedBox(
                            width: 84,
                            height: 36,
                            child: Center(
                              child: Text(
                                "Retry",
                                style: TextStyle(color: Colors.blue),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(
                        height: 16,
                      ),
                    ],
                  ),
                ),
              );
            },
            heroAttributes:
                PhotoViewHeroAttributes(tag: "$index/${logic.urls.length}"),
          );
        },
        pageController: logic.pageController,
        loadingBuilder: (context, event) {
          final idx = logic.index - 1;
          final pageKey = idx >= 0 && idx < logic.urls.length
              ? logic.data.translationKey(logic.order, idx)
              : null;
          return Center(
            child: _ReaderLoadingIndicator(
              event: event,
              translating: logic.translateAll,
              translationPageKey: pageKey,
              darkBackground: readerBgIsDark(context, logic),
            ),
          );
        },
        onPageChanged: (i) {
          if (i == 0) {
            if (!logic.data.hasEp) {
              logic.jumpByDeviceType(1);
              return;
            }
            logic.jumpToLastChapter();
          } else if (i == logic.urls.length + 1) {
            if (!logic.data.hasEp) {
              logic.jumpByDeviceType(i - 1);
              return;
            }
            logic.jumpToNextChapter();
          } else {
            logic.index = i;
            if (appdata.appSettings.useAutoBackground) {
              for (final p in [i - 1, i, i - 2]) {
                if (p >= 0 && p < logic.urls.length) {
                  logic.resolveAutoBackground(
                    p,
                    createImageProvider(type, logic, p, target),
                    context,
                  );
                }
              }
            }
            logic.update();
          }
        },
      ));
    }

    Widget buildComicImageOrEmpty({
      required int imageIndex,
      required BoxFit fit,
      required Alignment alignment
    }) {
      if(imageIndex < 0 || imageIndex >= logic.urls.length){
        return const SizedBox();
      }
      final size = MediaQuery.sizeOf(context);
      return ComicImage(
        key: ValueKey(imageIndex),
        image: createImageProvider(
            type, logic, imageIndex, target),
        fit: fit,
        alignment: alignment,
        translating: logic.isTranslated(imageIndex),
        translationPageKey: logic.data.translationKey(logic.order, imageIndex),
        autoBackground: appdata.appSettings.useAutoBackground,
        initialBackground: logic.autoBackgrounds['${logic.order}_$imageIndex'],
        onImageDecoded: (decoded) => logic.computeAutoBackgroundForImage(
          imageIndex,
          decoded,
          isLandscape: size.width > size.height,
        ),
      );
    }

    Widget buildType56() {
      int calcItemCount() {
        int count = logic.urls.length ~/ 2;
        if(logic.urls.length % 2 != 0) {
          count++;
        } else if(logic.singlePageForFirstScreen) {
          count++;
        }
        return count + 2;
      }

      return wrapWithAutoBackground(PhotoViewGallery.builder(
        key: Key(logic.readingMethod.index.toString()),
        backgroundDecoration: transparentDecoration,
        itemCount: calcItemCount(),
        reverse: logic.readingMethod == ReadingMethod.twoPageReversed,
        builder: (BuildContext context, int index) {
          if (index == 0 || index == calcItemCount() - 1) {
            return PhotoViewGalleryPageOptions.customChild(
                child: const SizedBox());
          }
          precacheComicImage(logic, context, index * 2 + 1, target);

          logic.photoViewControllers[index] ??= PhotoViewController();

          int firstImage = index * 2 - 2;
          if(firstImage % 2 != 0) {
            firstImage++;
          }
          if(logic.singlePageForFirstScreen) {
            firstImage--;
          }
          var images = <int>[
            firstImage,
            firstImage+1
          ];
          if(logic.readingMethod == ReadingMethod.twoPageReversed) {
            images = images.reversed.toList();
          }

          return PhotoViewGalleryPageOptions.customChild(
              controller: logic.photoViewControllers[index],
              child: Row(
                children: [
                  Expanded(
                    child: buildComicImageOrEmpty(
                      imageIndex: images[0],
                      fit: BoxFit.contain,
                      alignment: Alignment.centerRight,
                    ),
                  ),
                  Expanded(
                    child: buildComicImageOrEmpty(
                      imageIndex: images[1],
                      fit: BoxFit.contain,
                      alignment: Alignment.centerLeft,
                    ),
                  ),
                ],
              ));
        },
        pageController: logic.pageController,
        onPageChanged: (i) {
          if (i == 0) {
            if (!logic.data.hasEp || logic.order == 1) {
              logic.pageController.jumpByDeviceType(1);
              return;
            }
            logic.jumpToLastChapter();
          } else if (i == calcItemCount() - 1) {
            if (!logic.data.hasEp || logic.order == logic.data.eps?.length) {
              logic.pageController.jumpByDeviceType(logic.pageController.page!.round() - 1);
              return;
            }
            logic.jumpToNextChapter();
          } else {
            logic.index = logic.singlePageForFirstScreen
                ? (i * 2 - 2).clamp(1, logic.urls.length)
                : i * 2 - 1;
            logic.update();
          }
        },
      ));
    }

    Widget body;

    if (["1", "2", "3"].contains(appdata.readingMethod)) {
      body = buildType123();
    } else if (appdata.readingMethod == "4") {
      logic.photoViewControllers[0] ??= PhotoViewController();
      body = wrapWithAutoBackground(PhotoView.customChild(
          backgroundDecoration: transparentDecoration,
          key: Key(logic.order.toString()),
          minScale: 1.0,
          maxScale: 2.5,
          strictScale: true,
          controller: logic.photoViewControllers[0],
          onScaleEnd: (context, detail, value) {
            var prev = logic.currentScale;
            logic.currentScale = value.scale ?? 1.0;
            if ((prev <= 1.05 && logic.currentScale > 1.05) ||
                (prev > 1.05 && logic.currentScale <= 1.05)) {
              logic.update();
            }
            if (appdata.settings[43] != "1") {
              return false;
            }
            return updateLocation(context, logic.photoViewController);
          },
          child: SizedBox(
              width: MediaQuery.of(context).size.width,
              height: MediaQuery.of(context).size.height,
              child: buildType4())));
    } else {
      body = buildType56();
    }

    void onPointerSignal(PointerSignalEvent pointerSignal) {
      logic.mouseScroll = pointerSignal.kind == PointerDeviceKind.mouse;
      if (pointerSignal is PointerScrollEvent && !logic.isCtrlPressed) {
        if (logic.readingMethod != ReadingMethod.topToBottomContinuously) {
          pointerSignal.scrollDelta.dy > 0
              ? logic.jumpToNextPage()
              : logic.jumpToLastPage();
        } else {
          if ((logic.scrollController.position.pixels ==
                      logic.scrollController.position.minScrollExtent &&
                  pointerSignal.scrollDelta.dy < 0) ||
              (logic.scrollController.position.pixels ==
                      logic.scrollController.position.maxScrollExtent &&
                  pointerSignal.scrollDelta.dy > 0)) {
            logic.photoViewController.updateMultiple(
                position: logic.photoViewController.position -
                    Offset(0, pointerSignal.scrollDelta.dy));
          } else if (!App.isMacOS){
            logic.scrollController.smoothTo(pointerSignal.scrollDelta.dy);
          }
        }
      }
    }

    return Positioned.fill(
      top: App.isDesktop ? MediaQuery.of(context).padding.top : 0,
      child: Listener(
        onPointerSignal: onPointerSignal,
        onPointerPanZoomUpdate: (event) {
          if (event.kind == PointerDeviceKind.trackpad &&
              logic.readingMethod == ReadingMethod.topToBottomContinuously) {
            if (event.scale == 1.0) {
              logic.scrollController.smoothTo(0 - event.panDelta.dy * 1.2);
            }
          }
        },
        onPointerDown: (details) => logic.mouseScroll = false,
        child: NotificationListener<ScrollUpdateNotification>(
          child: body,
          onNotification: (notification) {
            TapController.lastScrollTime = DateTime.now();
            // update floating button
            var length = logic.data.eps?.length ?? 1;
            if (!logic.scrollController.hasClients) return false;
            if (logic.scrollController.position.pixels -
                        logic.scrollController.position.minScrollExtent <=
                    0 &&
                logic.order != 0) {
              logic.showFloatingButton(-1);
            } else if (logic.scrollController.position.pixels -
                        logic.scrollController.position.maxScrollExtent >=
                    0 &&
                logic.order < length) {
              logic.showFloatingButton(1);
            } else {
              logic.showFloatingButton(0);
            }

            return true;
          },
        ),
      ),
    );
  }

  /// create a image provider
  ImageProvider createImageProvider(
      ReadingType type, ComicReadingPageLogic logic, int index, String target) {

    return logic.data.createImageProvider(logic.order, index, logic.urls[index],
        translate: logic.isTranslated(index));
  }

  /// check current location of [PageView], update location when it is out of range.
  bool updateLocation(BuildContext context, PhotoViewController controller) {
    final width = MediaQuery.of(context).size.width;
    final height = MediaQuery.of(context).size.height;
    if (width / height < 1.2) {
      return false;
    }
    final currentLocation = controller.position;
    final scale = controller.scale ?? 1;
    final imageWidth = height / 1.2;
    final showWidth = width / scale;
    if (showWidth >= imageWidth && currentLocation.dx != 0) {
      controller.updateMultiple(
          position: Offset(controller.initial.position.dx, currentLocation.dy));
      return true;
    }
    if (showWidth < imageWidth) {
      final lEdge = (width - imageWidth) / 2;
      final rEdge = width - lEdge;
      final showLEdge =
          (0 - currentLocation.dx) / scale - showWidth / 2 + width / 2;
      final showREdge =
          (0 - currentLocation.dx) / scale + showWidth / 2 + width / 2;
      final updateValue = (width / 2 - (rEdge - showWidth / 2)) * scale;
      if (lEdge > showLEdge) {
        controller.updateMultiple(
            position: Offset(0 - updateValue, currentLocation.dy));
        return true;
      } else if (rEdge < showREdge) {
        controller.updateMultiple(
            position: Offset(updateValue, currentLocation.dy));
        return true;
      }
    }
    return false;
  }

  /// preload image
  void precacheComicImage(ComicReadingPageLogic logic, BuildContext context,
      int index, String target) {
    if (logic.requestedLoadingItems.length != logic.length) {
      logic.requestedLoadingItems = List.filled(logic.length + 1, false);
    }
    int precacheNum = int.parse(appdata.settings[28]) + index;
    for (; index < precacheNum; index++) {
      if (index >= logic.urls.length || logic.requestedLoadingItems[index]) {
        return;
      }
      final provider = createImageProvider(type, logic, index, target);
      precacheImage(provider, context);
      if (appdata.appSettings.useAutoBackground) {
        logic.resolveAutoBackground(index, provider, context);
      }
    }
    if (!ImageManager.haveTask) {
      precacheNum += 3;
      for (; index < precacheNum; index++) {
        if (index >= logic.urls.length || logic.requestedLoadingItems[index]) {
          return;
        }
        precacheImage(createImageProvider(type, logic, index, target), context);
      }
    }
  }
}

/// Reader image loading indicator:
/// - When translation is OFF: shows percentage + real-time network speed only.
/// - When translation is ON: shows download percentage/speed, then switches to
///   live [PageTranslationService] pipeline stages (cache → decode → OCR →
///   AI translate → lettering) with percentage.
class _ReaderLoadingIndicator extends StatefulWidget {
  const _ReaderLoadingIndicator({
    required this.event,
    this.translating = false,
    this.translationPageKey,
    this.darkBackground = false,
  });

  final ImageChunkEvent? event;
  final bool translating;
  final String? translationPageKey;
  final bool darkBackground;

  @override
  State<_ReaderLoadingIndicator> createState() =>
      _ReaderLoadingIndicatorState();
}

class _ReaderLoadingIndicatorState extends State<_ReaderLoadingIndicator> {
  int _lastBytes = 0;
  DateTime _lastSampleAt = DateTime.now();
  double? _bytesPerSec;

  @override
  void initState() {
    super.initState();
    _lastBytes = widget.event?.cumulativeBytesLoaded ?? 0;
    _lastSampleAt = DateTime.now();
  }

  @override
  void didUpdateWidget(covariant _ReaderLoadingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ev = widget.event;
    if (ev == null) {
      _lastBytes = 0;
      _bytesPerSec = null;
      _lastSampleAt = DateTime.now();
      return;
    }
    final bytes = ev.cumulativeBytesLoaded;
    final now = DateTime.now();
    if (bytes < _lastBytes) {
      _lastBytes = bytes;
      _bytesPerSec = null;
      _lastSampleAt = now;
      return;
    }
    final elapsedMs = now.difference(_lastSampleAt).inMilliseconds;
    if (elapsedMs >= 250 && bytes > _lastBytes) {
      final instant = (bytes - _lastBytes) / (elapsedMs / 1000.0);
      _bytesPerSec =
          _bytesPerSec == null ? instant : _bytesPerSec! * 0.6 + instant * 0.4;
      _lastBytes = bytes;
      _lastSampleAt = now;
    }
  }

  static String? _formatSpeed(double? bps) {
    if (bps == null || bps <= 0) return null;
    if (bps >= 1024 * 1024) {
      return '${(bps / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (bps >= 1024) {
      return '${(bps / 1024).toStringAsFixed(0)} KB/s';
    }
    return '${bps.round()} B/s';
  }

  @override
  Widget build(BuildContext context) {
    final textColor = widget.darkBackground
        ? Colors.white70
        : Theme.of(context).colorScheme.onSurfaceVariant;
    final trackColor = widget.darkBackground
        ? Colors.white24
        : Theme.of(context).colorScheme.surfaceContainerHigh;

    Widget buildContent(PageTranslationStatus? status) {
      final ev = widget.event;
      final expected = ev?.expectedTotalBytes;
      final loaded = ev?.cumulativeBytesLoaded ?? 0;
      final isWaitingTranslation = widget.translating &&
          status != null &&
          status.state == PageTranslationState.working;

      double? progress;
      String? label;

      if (isWaitingTranslation) {
        progress = status.progress;
        final pct = progress != null ? ' ${(progress * 100).round()}%' : '';
        label = '${status.stageLabel}$pct';
      } else {
        if (expected != null && expected > 0) {
          progress = (loaded / expected).clamp(0.0, 1.0);
        }
        final pctStr = progress != null ? '${(progress * 100).round()}%' : null;
        final speedStr = _formatSpeed(_bytesPerSec);
        if (pctStr != null && speedStr != null) {
          label = '$pctStr · $speedStr';
        } else {
          label = pctStr ?? speedStr;
        }
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(
              backgroundColor: trackColor,
              strokeWidth: 3,
              value: progress,
            ),
          ),
          if (label != null) ...[
            const SizedBox(height: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: textColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      );
    }

    if (!widget.translating || widget.translationPageKey == null) {
      return buildContent(null);
    }
    final service = PageTranslationService.instance;
    return ListenableBuilder(
      listenable: service,
      builder: (_, __) => buildContent(
        service.statusOf(widget.translationPageKey!),
      ),
    );
  }
}