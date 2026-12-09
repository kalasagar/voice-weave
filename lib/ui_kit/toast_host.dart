import 'package:material_ui/material_ui.dart';

import '../core_app/toaster.dart';

/// Shows the current [Toaster] message at the bottom centre of [child].
class ToastHost extends StatelessWidget {
  const ToastHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      child,
      ListenableBuilder(
        listenable: Toaster.instance,
        builder: (context, _) {
          final t = Toaster.instance.current;
          return Positioned(
            left: 0,
            right: 0,
            bottom: 34,
            child: IgnorePointer(
              ignoring: t == null,
              child: AnimatedOpacity(
                opacity: t == null ? 0 : 1,
                duration: const Duration(milliseconds: 160),
                child: Center(
                  child: t == null
                      ? const SizedBox.shrink()
                      : _Pill(message: t),
                ),
              ),
            ),
          );
        },
      ),
    ],
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.message});

  final ToastMessage message;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xFF1C1C1E),
    elevation: 8,
    borderRadius: BorderRadius.circular(12),
    clipBehavior: Clip.antiAlias,
    child: Stack(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 11, 10, 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  message.text,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                ),
              ),
              const SizedBox(width: 12),
              if (message.actionLabel != null)
                TextButton(
                  onPressed: Toaster.instance.act,
                  child: Text(
                    message.actionLabel!,
                    style: const TextStyle(
                      color: Color(0xFF5CE0CF),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                color: Colors.white70,
                icon: const Icon(Icons.close),
                onPressed: Toaster.instance.dismiss,
              ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: TweenAnimationBuilder<double>(
            key: ObjectKey(message),
            tween: Tween(begin: 1, end: 0),
            duration: message.duration,
            builder: (_, v, _) => Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: v,
                child: Container(height: 3, color: const Color(0xFF5CE0CF)),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
