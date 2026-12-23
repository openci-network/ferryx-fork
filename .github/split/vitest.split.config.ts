import base from "./vitest.config";
import { readFileSync } from "node:fs";
import { relative } from "node:path";
import { BaseSequencer, type TestSpecification } from "vitest/node";

const times: Record<string, number> = JSON.parse(readFileSync("../.github/split/ui.json", "utf8"));
const PER_FILE = 330; // 파일마다 드는 준비 시간(ms), 지난 실행의 전체 시간에서 계산

/** Vitest's own --shard, balanced by how long each file took last time. */
class TimedSequencer extends BaseSequencer {
  async shard(files: TestSpecification[]): Promise<TestSpecification[]> {
    const { index, count } = this.ctx.config.shard!;
    const weighed = files
      .map((spec) => ({ spec, key: `${spec.project.name}|${relative(this.ctx.config.root, spec.moduleId)}` }))
      .map((file) => ({ ...file, cost: PER_FILE + (times[file.key] ?? 0) }))
      .sort((a, b) => b.cost - a.cost || (a.key < b.key ? -1 : 1));
    const bins = Array.from({ length: count }, () => ({ cost: 0, specs: [] as TestSpecification[] }));
    for (const file of weighed) {
      const bin = bins.reduce((least, candidate) => (candidate.cost < least.cost ? candidate : least));
      bin.cost += file.cost;
      bin.specs.push(file.spec);
    }
    console.log(`split ${index}/${count}: ${bins[index - 1]!.specs.length} files, planned ${bins.map((bin) => Math.round(bin.cost / 1000)).join(" ")} s`);
    return bins[index - 1]!.specs;
  }
}

export default { ...base, test: { ...base.test, sequence: { sequencer: TimedSequencer } } };
