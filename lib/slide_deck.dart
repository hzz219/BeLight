import 'package:flutter/material.dart';
import 'motion.dart';

class SlideDeck extends StatefulWidget {
  final String name;
  final double height;
  final List<Widget> pages;
  final int initialPage;
  final ValueChanged<int>? onChanged;
  const SlideDeck({
    super.key,
    required this.name,
    required this.height,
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
          height: widget.height,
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
                  TickerMode(enabled: i == page, child: child),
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
