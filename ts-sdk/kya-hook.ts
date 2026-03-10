/**
 * AsterPay KYA Hook — TypeScript SDK
 *
 * Interact with the AsterPayKYAHook (ERC-8183) contract from Node.js / browser.
 * Covers: read KYA results, check wouldPass, create jobs with KYA hook, admin ops.
 */

import { ethers, type Signer, type Provider } from 'ethers';

// ──────────────── ABI fragments ────────────────

const KYA_HOOK_ABI = [
  // Read
  'function wouldPass(address provider) view returns (bool passes, uint8 score, string tier, bool sanctionsClear)',
  'function getJobKYA(uint256 jobId) view returns (tuple(address provider, uint8 trustScore, bool sanctionsClear, uint256 checkedAt))',
  'function minTrustScore() view returns (uint8)',
  'function maxScoreAge() view returns (uint256)',
  'function sanctionsEnabled() view returns (bool)',
  'function owner() view returns (address)',
  // Admin
  'function setMinTrustScore(uint8 score)',
  'function setMaxScoreAge(uint256 age)',
  'function setSanctionsEnabled(bool enabled)',
  // Events
  'event KYAVerified(uint256 indexed jobId, address indexed provider, uint8 trustScore, string tier)',
  'event KYABlocked(uint256 indexed jobId, address indexed provider, string reason)',
  'event ReputationPositive(uint256 indexed jobId, address indexed provider, address indexed evaluator, bytes32 reason)',
  'event ReputationNegative(uint256 indexed jobId, address indexed provider, address indexed evaluator, bytes32 reason)',
];

const ACP_ABI = [
  'function createJob(address provider, address evaluator, uint256 expiredAt, string description, address hook) returns (uint256)',
  'function setProvider(uint256 jobId, address provider, bytes optParams)',
  'function setBudget(uint256 jobId, uint256 amount, bytes optParams)',
  'function fund(uint256 jobId, uint256 expectedBudget, bytes optParams)',
  'function submit(uint256 jobId, bytes32 deliverable, bytes optParams)',
  'function complete(uint256 jobId, bytes32 reason, bytes optParams)',
  'function reject(uint256 jobId, bytes32 reason, bytes optParams)',
  'function getJob(uint256 jobId) view returns (tuple(uint8 status, address client, address provider, address evaluator, address hook, uint256 budget, uint256 expiredAt))',
];

// ──────────────── Types ────────────────

export interface KYAResult {
  provider: string;
  trustScore: number;
  sanctionsClear: boolean;
  checkedAt: Date;
}

export interface WouldPassResult {
  passes: boolean;
  score: number;
  tier: string;
  sanctionsClear: boolean;
}

export interface KYAVerifiedEvent {
  jobId: bigint;
  provider: string;
  trustScore: number;
  tier: string;
}

export interface ReputationEvent {
  jobId: bigint;
  provider: string;
  evaluator: string;
  reason: string;
  positive: boolean;
}

// ──────────────── SDK ────────────────

export class AsterPayKYAHookSDK {
  public readonly hookContract: ethers.Contract;
  public readonly acpContract: ethers.Contract;

  constructor(
    hookAddress: string,
    acpAddress: string,
    signerOrProvider: Signer | Provider,
  ) {
    this.hookContract = new ethers.Contract(hookAddress, KYA_HOOK_ABI, signerOrProvider);
    this.acpContract  = new ethers.Contract(acpAddress, ACP_ABI, signerOrProvider);
  }

  // ═══════════════ Pre-flight checks ═══════════════

  /** Check if a provider would pass KYA (view call, no gas) */
  async wouldPass(provider: string): Promise<WouldPassResult> {
    const [passes, score, tier, sanctionsClear] =
      await this.hookContract.wouldPass(provider);
    return {
      passes,
      score: Number(score),
      tier,
      sanctionsClear,
    };
  }

  // ═══════════════ Job lifecycle with KYA ═══════════════

  /**
   * Create a job on ACP with this KYA hook attached.
   * The hook runs automatically on fund() and setProvider().
   */
  async createJobWithKYA(params: {
    provider: string;
    evaluator: string;
    expiredAt: number;
    description: string;
  }): Promise<bigint> {
    const tx = await this.acpContract.createJob(
      params.provider,
      params.evaluator,
      params.expiredAt,
      params.description,
      await this.hookContract.getAddress(),
    );
    const receipt = await tx.wait();
    const iface = this.acpContract.interface;
    for (const log of receipt.logs) {
      try {
        const parsed = iface.parseLog(log);
        if (parsed?.name === 'JobCreated') return parsed.args.jobId;
      } catch { /* skip */ }
    }
    throw new Error('JobCreated event not found in receipt');
  }

  /** Fund a job — triggers KYA beforeAction check on provider */
  async fundJob(jobId: bigint, expectedBudget: bigint): Promise<ethers.TransactionReceipt> {
    const tx = await this.acpContract.fund(jobId, expectedBudget, '0x');
    return tx.wait();
  }

  // ═══════════════ Read KYA results ═══════════════

  /** Get the cached KYA result for a completed check */
  async getJobKYA(jobId: bigint): Promise<KYAResult> {
    const r = await this.hookContract.getJobKYA(jobId);
    return {
      provider: r.provider,
      trustScore: Number(r.trustScore),
      sanctionsClear: r.sanctionsClear,
      checkedAt: new Date(Number(r.checkedAt) * 1000),
    };
  }

  // ═══════════════ Configuration ═══════════════

  async getConfig(): Promise<{
    minTrustScore: number;
    maxScoreAge: number;
    sanctionsEnabled: boolean;
    owner: string;
  }> {
    const [min, maxAge, sanctions, owner] = await Promise.all([
      this.hookContract.minTrustScore(),
      this.hookContract.maxScoreAge(),
      this.hookContract.sanctionsEnabled(),
      this.hookContract.owner(),
    ]);
    return {
      minTrustScore: Number(min),
      maxScoreAge: Number(maxAge),
      sanctionsEnabled: sanctions,
      owner,
    };
  }

  // ═══════════════ Admin (owner only) ═══════════════

  async setMinTrustScore(score: number): Promise<ethers.TransactionReceipt> {
    const tx = await this.hookContract.setMinTrustScore(score);
    return tx.wait();
  }

  async setMaxScoreAge(ageSeconds: number): Promise<ethers.TransactionReceipt> {
    const tx = await this.hookContract.setMaxScoreAge(ageSeconds);
    return tx.wait();
  }

  async setSanctionsEnabled(enabled: boolean): Promise<ethers.TransactionReceipt> {
    const tx = await this.hookContract.setSanctionsEnabled(enabled);
    return tx.wait();
  }

  // ═══════════════ Events ═══════════════

  /** Listen for KYAVerified events */
  onKYAVerified(callback: (e: KYAVerifiedEvent) => void): void {
    this.hookContract.on('KYAVerified', (jobId, provider, trustScore, tier) => {
      callback({ jobId, provider, trustScore: Number(trustScore), tier });
    });
  }

  /** Listen for KYABlocked events */
  onKYABlocked(callback: (e: { jobId: bigint; provider: string; reason: string }) => void): void {
    this.hookContract.on('KYABlocked', (jobId, provider, reason) => {
      callback({ jobId, provider, reason });
    });
  }

  /** Listen for reputation signals (both positive and negative) */
  onReputation(callback: (e: ReputationEvent) => void): void {
    this.hookContract.on('ReputationPositive', (jobId, provider, evaluator, reason) => {
      callback({ jobId, provider, evaluator, reason, positive: true });
    });
    this.hookContract.on('ReputationNegative', (jobId, provider, evaluator, reason) => {
      callback({ jobId, provider, evaluator, reason, positive: false });
    });
  }

  /** Query past KYAVerified events */
  async queryKYAHistory(fromBlock: number, toBlock?: number): Promise<KYAVerifiedEvent[]> {
    const filter = this.hookContract.filters.KYAVerified();
    const logs = await this.hookContract.queryFilter(filter, fromBlock, toBlock ?? 'latest');
    return logs.map((log: any) => ({
      jobId: log.args.jobId,
      provider: log.args.provider,
      trustScore: Number(log.args.trustScore),
      tier: log.args.tier,
    }));
  }

  /** Remove all event listeners */
  removeAllListeners(): void {
    this.hookContract.removeAllListeners();
  }
}

// ──────────────── Convenience factory ────────────────

/** Base Mainnet defaults */
export const BASE_MAINNET = {
  chainalysis: '0x3A91A31cB3dC49b4db9Ce721F50a9D076c8D739B',
  erc8004Registry: '0x8004A169FB4a3325136EB29fA0ceB6D2e539a432',
};

export function createKYAHookSDK(
  hookAddress: string,
  acpAddress: string,
  signerOrProvider: Signer | Provider,
): AsterPayKYAHookSDK {
  return new AsterPayKYAHookSDK(hookAddress, acpAddress, signerOrProvider);
}
