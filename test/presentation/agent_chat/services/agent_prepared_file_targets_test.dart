import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_prepared_file_targets.dart';

void main() {
  test('save_generated_image reports its own destination', () {
    expect(
      preparedFileTargets('save_generated_image', const {
        'destination_path': '/home/alice/out.png',
      }),
      ['/home/alice/out.png'],
    );
    expect(
      preparedFileTargets('save_generated_image', const {
        'destination_path': '',
      }),
      isEmpty,
    );
  });

  test('unrelated tools report no file target', () {
    expect(
      preparedFileTargets('search_tags', const {
        'destination_path': '/home/alice/out.png',
      }),
      isEmpty,
    );
  });
}
