import { describe, expect, it } from "vitest";
import { Cl } from "@stacks/transactions";

const deployer = "ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM"; // platform
const user1 = "ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5"; // wallet_1
const user2 = "ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG"; // wallet_2
const intruder = "ST2NEB84ASENDXKYGJPQW86YXQCEFEX2ZQPG87ND";  // wallet_3

// 32-byte hash buffer (sha256 of "test")
const TEST_SCORE_HASH = Cl.buffer(
    new Uint8Array(Buffer.from("9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08", "hex"))
);
const TEST_IPFS_CID = Cl.stringAscii("bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi");

// Helper to anchor a reputation
function anchorReputation(
    user = user1,
    tier = 3,     // Gold
    jobs = 25,
    ars = 472,    // 4.72 → stored as 472
    crs = 455,    // 4.55 → stored as 455
    caller = deployer
) {
    return simnet.callPublicFn(
        "ozi-reputation",
        "update-reputation",
        [
            Cl.principal(user),
            TEST_SCORE_HASH,
            TEST_IPFS_CID,
            Cl.uint(tier),
            Cl.uint(jobs),
            Cl.uint(ars),
            Cl.uint(crs),
        ],
        caller
    );
}

describe("ozi-reputation: update-reputation", () => {
    it("platform can anchor a reputation and get correct response", () => {
        const result = anchorReputation(user1, 3, 25, 472, 455);
        expect(result.result).toBeOk(
            Cl.tuple({
                user: Cl.principal(user1),
                tier: Cl.uint(3),
                "ars-score-x100": Cl.uint(472),
                "crs-score-x100": Cl.uint(455),
                "block-anchored": Cl.uint(simnet.blockHeight),
            })
        );
    });

    it("non-platform caller gets ERR-NOT-AUTHORIZED (u200)", () => {
        const result = anchorReputation(user1, 3, 25, 472, 455, intruder);
        expect(result.result).toBeErr(Cl.uint(200));
    });

    it("tier u0 is invalid → ERR-INVALID-TIER (u202)", () => {
        const result = anchorReputation(user1, 0, 25, 472, 455);
        expect(result.result).toBeErr(Cl.uint(202));
    });

    it("tier u6 is invalid → ERR-INVALID-TIER (u202)", () => {
        const result = anchorReputation(user1, 6, 25, 472, 455);
        expect(result.result).toBeErr(Cl.uint(202));
    });

    it("ARS score above 500 gets ERR-INVALID-SCORE (u203)", () => {
        const result = anchorReputation(user1, 3, 25, 501, 455);
        expect(result.result).toBeErr(Cl.uint(203));
    });

    it("CRS score above 500 gets ERR-INVALID-SCORE (u203)", () => {
        const result = anchorReputation(user1, 3, 25, 472, 501);
        expect(result.result).toBeErr(Cl.uint(203));
    });

    it("update-count increments with each repeated anchor", () => {
        anchorReputation(user1, 2, 8, 380, 360);
        anchorReputation(user1, 3, 25, 460, 440);
        anchorReputation(user1, 3, 27, 465, 445);

        const rep = simnet.callReadOnlyFn(
            "ozi-reputation", "get-reputation",
            [Cl.principal(user1)], deployer
        );
        expect(rep.result).toBeSome(expect.anything());
        // Extract and verify update-count = 3
        const data = rep.result as any;
        const updateCount = data.value.value["update-count"];
        expect(updateCount).toBeUint(3);
    });
});

describe("ozi-reputation: get-reputation", () => {
    it("returns none for unknown user", () => {
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "get-reputation", [Cl.principal(user2)], deployer
        );
        expect(result.result).toBeNone();
    });

    it("returns some after anchoring", () => {
        anchorReputation(user1, 4, 55, 480, 460);
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "get-reputation", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeSome(expect.anything());
    });

    it("get-tier returns correct tier after anchor", () => {
        anchorReputation(user1, 5, 110, 490, 485); // Elite
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "get-tier", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeOk(Cl.uint(5)); // Elite
    });

    it("get-tier returns ERR-USER-NOT-FOUND (u201) for unknown user", () => {
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "get-tier", [Cl.principal(user2)], deployer
        );
        expect(result.result).toBeErr(Cl.uint(201));
    });
});

describe("ozi-reputation: is-gold-or-above (composable)", () => {
    it("returns false for unknown user", () => {
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "is-gold-or-above", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeBool(false);
    });

    it("returns false for Bronze user (tier 1)", () => {
        anchorReputation(user1, 1, 2, 310, 300);
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "is-gold-or-above", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeBool(false);
    });

    it("returns false for Silver user (tier 2)", () => {
        anchorReputation(user1, 2, 10, 380, 360);
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "is-gold-or-above", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeBool(false);
    });

    it("returns true for Gold user (tier 3)", () => {
        anchorReputation(user1, 3, 25, 460, 440);
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "is-gold-or-above", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeBool(true);
    });

    it("returns true for Platinum user (tier 4)", () => {
        anchorReputation(user1, 4, 55, 475, 465);
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "is-gold-or-above", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeBool(true);
    });

    it("returns true for Elite user (tier 5)", () => {
        anchorReputation(user1, 5, 105, 490, 480);
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "is-gold-or-above", [Cl.principal(user1)], deployer
        );
        expect(result.result).toBeBool(true);
    });
});

describe("ozi-reputation: get-tier-name", () => {
    const tierNames = [
        { tier: 1, name: "bronze" },
        { tier: 2, name: "silver" },
        { tier: 3, name: "gold" },
        { tier: 4, name: "platinum" },
        { tier: 5, name: "elite" },
    ];

    for (const { tier, name } of tierNames) {
        it(`tier ${tier} → "${name}"`, () => {
            const result = simnet.callReadOnlyFn(
                "ozi-reputation", "get-tier-name", [Cl.uint(tier)], deployer
            );
            expect(result.result).toBeAscii(name);
        });
    }

    it("tier 0 (invalid) returns 'bronze' (default)", () => {
        const result = simnet.callReadOnlyFn(
            "ozi-reputation", "get-tier-name", [Cl.uint(0)], deployer
        );
        expect(result.result).toBeAscii("bronze");
    });
});

describe("ozi-reputation: total-anchored-users counter", () => {
    it("starts at zero", () => {
        const count = simnet.callReadOnlyFn(
            "ozi-reputation", "get-total-anchored-users", [], deployer
        );
        expect(count.result).toBeUint(0);
    });

    it("increments when new unique users are anchored", () => {
        anchorReputation(user1, 2, 8, 380, 360);
        anchorReputation(user2, 3, 22, 460, 440);

        const count = simnet.callReadOnlyFn(
            "ozi-reputation", "get-total-anchored-users", [], deployer
        );
        expect(count.result).toBeUint(2);
    });

    it("does NOT increment when same user is re-anchored", () => {
        anchorReputation(user1, 2, 8, 380, 360);
        anchorReputation(user1, 3, 25, 460, 440); // same user
        anchorReputation(user1, 4, 55, 475, 465); // same user again

        const count = simnet.callReadOnlyFn(
            "ozi-reputation", "get-total-anchored-users", [], deployer
        );
        expect(count.result).toBeUint(1); // still just 1 unique user
    });
});
