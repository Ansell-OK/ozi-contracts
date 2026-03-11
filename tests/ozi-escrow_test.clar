;; OZI Escrow Contract — Tests (ozi-escrow_test.clar)
;; Run with: clarinet test
;;
;; Covers:
;;   1. create-escrow — valid, duplicate, unauthorized, zero amount
;;   2. fund-escrow   — valid, wrong caller, wrong status
;;   3. confirm-completion — client, artisan, unauthorized
;;   4. release-funds — valid, unauthorized, wrong status
;;   5. raise-dispute — valid, double raise, unauthorized
;;   6. resolve-dispute — u0/u1/u2 resolutions
;;   7. emergency-refund

;; NOTE: Clarinet unit tests use Clarinet's test framework (vitest-like assertions).
;; These tests use the Clarinet v2 JS/TS test runner. See tests/ozi-escrow.test.ts

;; This file documents the test scenarios in Clarity pseudo-code for reference.
;; The actual runnable tests are in tests/ozi-escrow.test.ts (TypeScript + Clarinet SDK)
