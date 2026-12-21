import 'package:flutter/material.dart';

enum StudioFinish { gold, orbit, soft }

class StudioButton extends StatelessWidget {
  const StudioButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.finish = StudioFinish.gold,
  });
  final Widget child;
  final VoidCallback? onPressed;
  final StudioFinish finish;

  @override
  Widget build(BuildContext context) {
    final dark = finish == StudioFinish.orbit;
    final ink = dark ? const Color(0xffffdf9d) : const Color(0xff24170b);
    return Opacity(
      opacity: onPressed == null ? .55 : 1,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(17),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xffffdfa5), width: 1.1),
            borderRadius: BorderRadius.circular(17),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: switch (finish) {
                StudioFinish.gold => const [
                  Color(0xffc69452),
                  Color(0xffffedbb),
                  Color(0xffefc583),
                  Color(0xffba874e),
                ],
                StudioFinish.soft => const [
                  Color(0xfffff0d7),
                  Color(0xffd4af89),
                ],
                StudioFinish.orbit => const [
                  Color(0xff524030),
                  Color(0xff262321),
                ],
              },
            ),
          ),
          child: InkWell(
            onTap: onPressed,
            child: CustomPaint(
              painter: _Filaments(finish),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Center(
                    child: IconTheme(
                      data: IconThemeData(color: ink, size: 21),
                      child: DefaultTextStyle(
                        style: TextStyle(
                          color: ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Filaments extends CustomPainter {
  const _Filaments(this.finish);
  final StudioFinish finish;
  @override
  void paint(Canvas canvas, Size size) {
    if (finish == StudioFinish.soft) return;
    final w = size.width, h = size.height;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .75;
    if (finish == StudioFinish.orbit) {
      canvas.save();
      canvas.translate(w * .88, h * .53);
      canvas.rotate(-.36);
      for (final radius in [1.0, 1.45]) {
        p.color = const Color(0x99ebbe7d);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset.zero,
            width: h * radius * 2,
            height: h * radius * .52,
          ),
          p,
        );
      }
      canvas.restore();
    } else {
      for (var i = 0; i < 5; i++) {
        p.color = Color.fromRGBO(255, 236, 186, .8 - i * .12);
        canvas.drawPath(
          Path()
            ..moveTo(w * .57, h)
            ..quadraticBezierTo(w * .81, h, w, h * i * .21),
          p,
        );
      }
    }
    final x = w * .93, y = h * .43;
    p
      ..style = PaintingStyle.fill
      ..color = const Color(0xfffff3c8);
    canvas.drawPath(
      Path()
        ..moveTo(x, y - 5)
        ..lineTo(x + 1, y - 1)
        ..lineTo(x + 5, y)
        ..lineTo(x + 1, y + 1)
        ..lineTo(x, y + 5)
        ..lineTo(x - 1, y + 1)
        ..lineTo(x - 5, y)
        ..lineTo(x - 1, y - 1)
        ..close(),
      p,
    );
  }

  @override
  bool shouldRepaint(_Filaments oldDelegate) => finish != oldDelegate.finish;
}
