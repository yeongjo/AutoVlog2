import '../models/timeline_project.dart';

enum TimelineEditCommandType {
  split,
  bladeSplit,
  rippleTrimStart,
  rippleTrimEnd,
  rippleDelete,
  liftDelete,
}

class TimelineEditRecord {
  final TimelineEditCommandType type;
  final TimelineProject before;
  final TimelineProject after;

  const TimelineEditRecord({
    required this.type,
    required this.before,
    required this.after,
  });
}

class TimelineEditingHistory {
  final TimelineProject project;
  final List<TimelineEditRecord> undoStack;
  final List<TimelineEditRecord> redoStack;

  const TimelineEditingHistory({
    required this.project,
    this.undoStack = const [],
    this.redoStack = const [],
  });

  bool get canUndo => undoStack.isNotEmpty;

  bool get canRedo => redoStack.isNotEmpty;

  TimelineEditingHistory apply(
    TimelineEditCommandType type,
    TimelineProject Function(TimelineProject project) edit,
  ) {
    final after = edit(project);
    if (identical(after, project)) return this;

    return TimelineEditingHistory(
      project: after,
      undoStack: [
        ...undoStack,
        TimelineEditRecord(type: type, before: project, after: after),
      ],
    );
  }

  TimelineEditingHistory undo() {
    if (!canUndo) return this;

    final record = undoStack.last;
    return TimelineEditingHistory(
      project: record.before,
      undoStack: undoStack.sublist(0, undoStack.length - 1),
      redoStack: [...redoStack, record],
    );
  }

  TimelineEditingHistory redo() {
    if (!canRedo) return this;

    final record = redoStack.last;
    return TimelineEditingHistory(
      project: record.after,
      undoStack: [...undoStack, record],
      redoStack: redoStack.sublist(0, redoStack.length - 1),
    );
  }
}
