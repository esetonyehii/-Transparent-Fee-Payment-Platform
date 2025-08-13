import { describe, it, expect, beforeEach } from 'vitest';
import { Clarinet, Tx, Chain, Account, types } from '@hirosystems/clarinet-sdk';

describe('ClearPay Transparent Fee Payment Platform', () => {
  let chain;
  let accounts;
  let deployer;
  let user1;
  let user2;

  beforeEach(() => {
    const clarinet = new Clarinet();
    chain = clarinet.createEmptyChain();
    accounts = clarinet.getAccounts();
    deployer = accounts.get('deployer');
    user1 = accounts.get('wallet_1');
    user2 = accounts.get('wallet_2');
  });

  describe('Fee Calculation', () => {
    it('should calculate correct fee breakdown for 100 STX', () => {
      const amount = 100000000; // 100 STX in microSTX

      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'get-fee-breakdown',
          [types.uint(amount)],
          deployer.address
        )
      ]);

      const result = block.receipts[0].result;
      expect(result).toContain('base-fee-rate');
      expect(result).toContain('total-fees');
      expect(result).toContain('total-to-pay');
    });

    it('should return zero fees for zero amount', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'get-fee-breakdown',
          [types.uint(0)],
          deployer.address
        )
      ]);

      const result = block.receipts[0].result.expectOk();
      expect(result.amount).toBe(0);
    });
  });

  describe('User Balance Management', () => {
    it('should allow user to deposit funds', () => {
      const depositAmount = 50000000; // 50 STX

      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'deposit',
          [types.uint(depositAmount)],
          user1.address
        )
      ]);

      const receipt = block.receipts[0];
      expect(receipt.result.expectOk()).toBe(depositAmount);
    });

    it('should track user balance correctly', () => {
      const depositAmount = 30000000; // 30 STX

      // Deposit funds
      chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'deposit',
          [types.uint(depositAmount)],
          user1.address
        )
      ]);

      // Check balance
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'get-balance',
          [types.principal(user1.address)],
          user1.address
        )
      ]);

      expect(block.receipts[0].result).toBe(depositAmount);
    });

    it('should reject deposit of zero amount', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'deposit',
          [types.uint(0)],
          user1.address
        )
      ]);

      block.receipts[0].result.expectErr(types.uint(102)); // ERR-INVALID-AMOUNT
    });
  });

  describe('Payment Creation', () => {
    beforeEach(() => {
      // Setup: user1 deposits funds
      chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'deposit',
          [types.uint(200000000)], // 200 STX
          user1.address
        )
      ]);
    });

    it('should create payment with transparent fee calculation', () => {
      const paymentAmount = 50000000; // 50 STX

      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'create-payment',
          [
            types.principal(user2.address),
            types.uint(paymentAmount),
            types.ascii('Test payment')
          ],
          user1.address
        )
      ]);

      const result = block.receipts[0].result.expectOk();
      expect(result['payment-id']).toBe(1);
      expect(result.amount).toBe(paymentAmount);
      expect(result.status).toBe('pending');
    });

    it('should reject payment to self', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'create-payment',
          [
            types.principal(user1.address), // Same as sender
            types.uint(10000000),
            types.ascii('Invalid payment')
          ],
          user1.address
        )
      ]);

      block.receipts[0].result.expectErr(types.uint(105)); // ERR-INVALID-RECIPIENT
    });

    it('should reject payment with insufficient balance', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'create-payment',
          [
            types.principal(user2.address),
            types.uint(500000000), // 500 STX (more than deposited)
            types.ascii('Too much')
          ],
          user1.address
        )
      ]);

      block.receipts[0].result.expectErr(types.uint(101)); // ERR-INSUFFICIENT-BALANCE
    });
  });

  describe('Payment Processing', () => {
    let paymentId;

    beforeEach(() => {
      // Setup: deposit and create payment
      chain.mineBlock([
        Tx.contractCall('clearpay', 'deposit', [types.uint(100000000)], user1.address)
      ]);

      const createBlock = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'create-payment',
          [
            types.principal(user2.address),
            types.uint(25000000), // 25 STX
            types.ascii('Test payment')
          ],
          user1.address
        )
      ]);

      paymentId = createBlock.receipts[0].result.expectOk()['payment-id'];
    });

    it('should process payment successfully', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'process-payment',
          [types.uint(paymentId)],
          user1.address
        )
      ]);

      const result = block.receipts[0].result.expectOk();
      expect(result['payment-id']).toBe(paymentId);
      expect(result.status).toBe('completed');
      expect(result['amount-transferred']).toBe(25000000);
    });

    it('should update recipient balance after payment', () => {
      // Process payment
      chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'process-payment',
          [types.uint(paymentId)],
          user1.address
        )
      ]);

      // Check recipient balance
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'get-balance',
          [types.principal(user2.address)],
          user2.address
        )
      ]);

      expect(block.receipts[0].result).toBe(25000000); // 25 STX received
    });

    it('should prevent unauthorized payment processing', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'process-payment',
          [types.uint(paymentId)],
          user2.address // Wrong user trying to process
        )
      ]);

      block.receipts[0].result.expectErr(types.uint(100)); // ERR-NOT-AUTHORIZED
    });
  });

  describe('Payment Cancellation', () => {
    let paymentId;

    beforeEach(() => {
      chain.mineBlock([
        Tx.contractCall('clearpay', 'deposit', [types.uint(100000000)], user1.address)
      ]);

      const createBlock = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'create-payment',
          [types.principal(user2.address), types.uint(20000000), types.ascii('Test')],
          user1.address
        )
      ]);

      paymentId = createBlock.receipts[0].result.expectOk()['payment-id'];
    });

    it('should cancel pending payment', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'cancel-payment',
          [types.uint(paymentId)],
          user1.address
        )
      ]);

      const result = block.receipts[0].result.expectOk();
      expect(result['payment-id']).toBe(paymentId);
      expect(result.status).toBe('cancelled');
    });
  });

  describe('Fee Rate Management', () => {
    it('should allow owner to update base fee rate', () => {
      const newRate = 300; // 3%

      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'update-base-fee-rate',
          [types.uint(newRate)],
          deployer.address
        )
      ]);

      expect(block.receipts[0].result.expectOk()).toBe(newRate);
    });

    it('should reject fee rate update from non-owner', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'clearpay',
          'update-base-fee-rate',
          [types.uint(300)],
          user1.address // Not the owner
        )
      ]);

      block.receipts[0].result.expectErr(types.uint(100)); // ERR-NOT-AUTHORIZED
    });
  });
});