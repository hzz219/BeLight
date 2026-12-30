import 'package:flutter/material.dart';
import 'motion.dart';
import 'package:flutter/rendering.dart';

class SlideDeck extends StatefulWidget {
  final String name;
  final double height;
  final bool fitPage;
  final List<Widget> pages;
  final int initialPage;
  final ValueChanged<int>? onChanged;
  const SlideDeck({
    super.key,
    required this.name,
    required this.height,
    this.fitPage = false,
    required this.pages,
    this.initialPage = 0,
    this.onChanged,
  });
  @override
  State<SlideDeck> createState() => _SlideDeckState();
}

class _SlideDeckState extends State<SlideDeck> {
  late final controller = PageController(
    initialPage: widget.initialPage,
    keepPage: false,
  );
  final heights = <int, double>{};
  late int page = widget.initialPage;
  @override
  void didUpdateWidget(SlideDeck old) {
    super.didUpdateWidget(old);
    if (old.initialPage != widget.initialPage &&
        page != widget.initialPage &&
        controller.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && controller.hasClients && page != widget.initialPage) {
          controller.jumpToPage(widget.initialPage);
        }
      });
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: widget.fitPage
              ? heights[page] ?? widget.height
              : widget.height,
          child: Overscroll3DTilt(
            axis: Axis.horizontal,
            child: PageView(
              controller: controller,
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              onPageChanged: (i) {
                setState(() => page = i);
                widget.onChanged?.call(i);
              },
              children: [
                for (final (i, child) in widget.pages.indexed)
                  TickerMode(
                    enabled: i == page,
                    child: widget.fitPage
                        ? _MeasuredPage(
                            onHeight: (height) {
                              if (mounted && heights[i] != height) {
                                setState(() => heights[i] = height);
                              }
                            },
                            child: child,
                          )
                        : child,
                  ),
              ],
            ),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.pages.length; i++)
              Semantics(
                button: true,
                selected: i == page,
                label: '${widget.name}第${i + 1}页',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => controller.animateToPage(
                    i,
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOut,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3,
                      vertical: 6,
                    ),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: i == page ? 16 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: i == page ? c.primary : const Color(0xffc0c7d4),
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

// PageView gives its children a tight viewport. Lay out the board at its
// natural height and resize the viewport after layout, including font changes.
class _MeasuredPage extends SingleChildRenderObjectWidget {
  final ValueChanged<double> onHeight;
  const _MeasuredPage({required this.onHeight, required super.child});
  @override
  _PageBox createRenderObject(BuildContext context) => _PageBox(onHeight);
  @override
  void updateRenderObject(BuildContext context, _PageBox renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _PageBox extends RenderProxyBox {
  _PageBox(this.onHeight);
  ValueChanged<double> onHeight;
  double? previous;
  @override
  void performLayout() {
    size = constraints.biggest;
    child!.layout(
      BoxConstraints.tightFor(width: size.width),
      parentUsesSize: true,
    );
    final height = child!.size.height;
    if (previous != height) {
      previous = height;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (attached && previous == height) onHeight(height);
      });
    }
  }
}
