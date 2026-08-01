// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.29;

import {Roles} from "@common/Roles.sol";
import {
    ControlledPnokReleasePublicValuesV1,
    ControlledPnokReleaseVerifierV1
} from "@norges-bank/ControlledPnokReleaseVerifierV1.sol";
import {Wnok} from "@norges-bank/Wnok.sol";
import {IPnokReleaseVerifierV1, IWnokBridgeTokenV1, WnokBridgeVaultV1} from "@norges-bank/WnokBridgeVaultV1.sol";
import {Test} from "forge-std/Test.sol";

/// @notice Exercises the concrete controlled-checkpoint verifier and WNOK
/// vault together. The isolated unit tests deliberately use mocks; these
/// vectors prove their shared route binding, signature domain, replay state,
/// and EVM-atomic failure behavior agree at the deployed boundary.
contract PnokBridgeIntegrationV1Test is Test {
    uint256 internal constant CHECKPOINT_SIGNER_KEY = 0xA11CE;
    bytes32 internal constant ROUTE_BINDING = keccak256("pnok-controlled-route-epoch-1");
    bytes32 internal constant PFTL_CHAIN_ID = keccak256("postfiat-pnok-controlled-demo-v1");
    bytes32 internal constant PFTL_GENESIS_HASH = keccak256("pftl-pnok-controlled-genesis");
    bytes32 internal constant DEPOSIT_NONCE = keccak256("pnok-source-deposit-1");
    string internal constant PFTL_RECIPIENT = "pf2ddefa436ad1ccc40b61e26409b334ace71b9fb2";

    address internal depositor = address(0xB0B);
    address internal recipient = address(0xA11CE);

    Wnok internal wnok;
    ControlledPnokReleaseVerifierV1 internal verifier;
    WnokBridgeVaultV1 internal vault;

    function setUp() public {
        wnok = new Wnok(address(this), "Wholesale NOK", "WNOK");
        verifier = new ControlledPnokReleaseVerifierV1(
            vm.addr(CHECKPOINT_SIGNER_KEY), PFTL_CHAIN_ID, PFTL_GENESIS_HASH, address(this)
        );
        vault = new WnokBridgeVaultV1(
            IWnokBridgeTokenV1(address(wnok)),
            IPnokReleaseVerifierV1(address(verifier)),
            address(wnok).codehash,
            address(this)
        );

        verifier.bindVault(address(vault));
        verifier.bindRoute(ROUTE_BINDING);
        vault.bindRoute(ROUTE_BINDING);

        wnok.add(depositor);
        wnok.add(address(vault));
        wnok.grantRole(Roles.TRANSFER_FROM_ROLE, address(vault));
        wnok.mint(depositor, 500);

        vm.prank(depositor);
        wnok.approve(address(vault), 500);
    }

    function test_depositAndControlledReleaseRoundTripUsesExactConservation() public {
        vm.prank(depositor);
        bytes32 depositId = vault.depositV2(500, PFTL_RECIPIENT, DEPOSIT_NONCE, ROUTE_BINDING);

        assertTrue(vault.depositSeen(depositId));
        assertEq(wnok.balanceOf(depositor), 0);
        assertEq(wnok.balanceOf(address(vault)), 500);

        wnok.add(recipient);
        bytes memory publicValues = _publicValues(block.number + 10);
        bytes memory signature = _sign(publicValues);
        bytes32 withdrawalId = vault.release(publicValues, signature);

        assertEq(withdrawalId, keccak256("pnok-withdrawal-1"));
        assertEq(wnok.balanceOf(address(vault)), 490);
        assertEq(wnok.balanceOf(recipient), 10);
        assertTrue(verifier.consumedWithdrawalIdCommitment(withdrawalId));
        assertTrue(vault.consumedWithdrawalIdCommitment(withdrawalId));

        vm.expectRevert(
            abi.encodeWithSelector(ControlledPnokReleaseVerifierV1.WithdrawalAlreadyConsumed.selector, withdrawalId)
        );
        vault.release(publicValues, signature);

        assertEq(wnok.balanceOf(address(vault)), 490);
        assertEq(wnok.balanceOf(recipient), 10);
    }

    function test_failedVaultReleaseRollsBackVerifierConsumptionAtomically() public {
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, DEPOSIT_NONCE, ROUTE_BINDING);

        bytes memory publicValues = _publicValues(block.number + 10);
        bytes memory signature = _sign(publicValues);
        bytes32 withdrawalId = keccak256("pnok-withdrawal-1");
        bytes32 burnTxId = keccak256("pnok-burn-1");
        bytes32 packetDigest = keccak256("pnok-packet-1");

        vm.expectRevert(abi.encodeWithSelector(WnokBridgeVaultV1.RecipientNotAllowlisted.selector, recipient));
        vault.release(publicValues, signature);

        assertFalse(verifier.consumedWithdrawalIdCommitment(withdrawalId));
        assertFalse(verifier.consumedBurnTxIdCommitment(burnTxId));
        assertFalse(verifier.consumedPacketDigest(packetDigest));
        assertEq(wnok.balanceOf(address(vault)), 500);
        assertEq(wnok.balanceOf(recipient), 0);

        wnok.add(recipient);
        vault.release(publicValues, signature);
        assertEq(wnok.balanceOf(address(vault)), 490);
        assertEq(wnok.balanceOf(recipient), 10);
    }

    function _publicValues(uint256 validUntilSourceBlock) internal view returns (bytes memory) {
        return abi.encode(
            ControlledPnokReleasePublicValuesV1({
                schema: verifier.PUBLIC_VALUES_SCHEMA(),
                routeBinding: ROUTE_BINDING,
                pftlChainId: PFTL_CHAIN_ID,
                pftlGenesisHash: PFTL_GENESIS_HASH,
                pftlHeight: 123,
                pftlBlockHash: keccak256("pftl-block-123"),
                pftlStateCommitment: keccak256("pftl-state-123"),
                recipient: recipient,
                amount: 10,
                withdrawalIdCommitment: keccak256("pnok-withdrawal-1"),
                burnTxIdCommitment: keccak256("pnok-burn-1"),
                packetDigest: keccak256("pnok-packet-1"),
                validUntilSourceBlock: uint64(validUntilSourceBlock)
            })
        );
    }

    function _sign(bytes memory publicValues) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(CHECKPOINT_SIGNER_KEY, verifier.authorizationDigest(publicValues));
        return abi.encodePacked(r, s, v);
    }
}
