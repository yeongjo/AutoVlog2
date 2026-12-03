#!/usr/bin/env python3
"""faster-whisper CLI wrapper used by AutoVlog when faster-whisper exe is not on PATH."""
import sys
import argparse
import os

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('audio', help='Audio file path')
    parser.add_argument('--language', default='ko')
    parser.add_argument('--model', default='base')
    parser.add_argument('--output_format', default='srt')
    parser.add_argument('--output_dir', default='.')
    parser.add_argument('--temperature', type=float, default=0.0)
    parser.add_argument('--no_speech_threshold', type=float, default=0.6)
    parser.add_argument('--compression_ratio_threshold', type=float, default=2.4)
    parser.add_argument('--condition_on_previous_text', default='False')
    parser.add_argument('--vad_filter', default='True')
    parser.add_argument('--vad_threshold', type=float, default=0.5)
    parser.add_argument('--device', default='cpu')
    parser.add_argument('--compute_type', default='int8')
    args = parser.parse_args()

    from faster_whisper import WhisperModel

    device = args.device if args.device in ('cpu', 'cuda') else 'cpu'
    compute_type = args.compute_type if device == 'cuda' else 'int8'

    model = WhisperModel(args.model, device=device, compute_type=compute_type)

    vad_filter = args.vad_filter.lower() == 'true'
    condition_on_previous_text = args.condition_on_previous_text.lower() == 'true'

    segments, _ = model.transcribe(
        args.audio,
        language=args.language if args.language != 'auto' else None,
        temperature=args.temperature,
        no_speech_threshold=args.no_speech_threshold,
        compression_ratio_threshold=args.compression_ratio_threshold,
        condition_on_previous_text=condition_on_previous_text,
        vad_filter=vad_filter,
        vad_parameters={'threshold': args.vad_threshold, 'min_silence_duration_ms': 500},
    )

    # Write SRT
    basename = os.path.splitext(os.path.basename(args.audio))[0]
    out_path = os.path.join(args.output_dir, basename + '.srt')
    with open(out_path, 'w', encoding='utf-8') as f:
        for i, seg in enumerate(segments, 1):
            def fmt(t):
                h = int(t // 3600)
                m = int((t % 3600) // 60)
                s = int(t % 60)
                ms = int((t - int(t)) * 1000)
                return f'{h:02d}:{m:02d}:{s:02d},{ms:03d}'
            f.write(f'{i}\n{fmt(seg.start)} --> {fmt(seg.end)}\n{seg.text.strip()}\n\n')

if __name__ == '__main__':
    main()
