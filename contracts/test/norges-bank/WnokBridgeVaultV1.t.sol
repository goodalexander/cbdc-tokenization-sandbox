// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.29;

import {Roles} from "@common/Roles.sol";
import {Wnok} from "@norges-bank/Wnok.sol";
import {IPnokReleaseVerifierV1, IWnokBridgeTokenV1, WnokBridgeVaultV1} from "@norges-bank/WnokBridgeVaultV1.sol";
import {Test} from "forge-std/Test.sol";

contract MockPnokReleaseVerifierV1 is IPnokReleaseVerifierV1 {
    error InvalidProof();
    error ProofAlreadyConsumed(bytes32 proofHash);

    mapping(bytes32 proofHash => bool consumed) public proofConsumed;

    function verifyAndConsume(bytes calldata publicValues, bytes calldata proofBytes)
        external
        returns (
            address recipient,
            uint256 amount,
            bytes32 withdrawalIdCommitment,
            bytes32 burnTxIdCommitment,
            bytes32 packetDigest
        )
    {
        if (keccak256(proofBytes) != keccak256("controlled-pnok-proof")) {
            revert InvalidProof();
        }
        bytes32 proofHash = keccak256(abi.encode(msg.sender, publicValues, proofBytes));
        if (proofConsumed[proofHash]) revert ProofAlreadyConsumed(proofHash);
        proofConsumed[proofHash] = true;
        return abi.decode(publicValues, (address, uint256, bytes32, bytes32, bytes32));
    }
}

contract WnokBridgeVaultV1Test is Test {
    Wnok internal wnok;
    MockPnokReleaseVerifierV1 internal verifier;
    WnokBridgeVaultV1 internal vault;

    address internal depositor = address(0xB0B);
    address internal recipient = address(0xA11CE);
    address internal outsider = address(0xBAD);

    bytes32 internal constant NONCE = keccak256("pnok-deposit-1");
    bytes32 internal constant ROUTE_BINDING = keccak256("pnok-controlled-route-epoch-1");
    string internal constant PFTL_RECIPIENT = "pf2ddefa436ad1ccc40b61e26409b334ace71b9fb2";

    function setUp() public {
        wnok = new Wnok(address(this), "Wholesale NOK", "WNOK");
        verifier = new MockPnokReleaseVerifierV1();
        vault =
            new WnokBridgeVaultV1(IWnokBridgeTokenV1(address(wnok)), verifier, address(wnok).codehash, address(this));
        vault.bindRoute(ROUTE_BINDING);

        wnok.add(depositor);
        wnok.add(recipient);
        wnok.add(address(vault));
        wnok.grantRole(Roles.TRANSFER_FROM_ROLE, address(vault));
        wnok.mint(depositor, 500);

        vm.prank(depositor);
        wnok.approve(address(vault), 500);
    }

    function test_depositLocksExactWnokAndUsesCanonicalDepositId() public {
        bytes32 recipientHash = keccak256(bytes(PFTL_RECIPIENT));
        bytes32 expectedDepositId = keccak256(
            abi.encode(
                "postfiat.erc20_bridge.deposit.v2",
                block.chainid,
                address(vault),
                address(wnok),
                depositor,
                uint256(500),
                recipientHash,
                NONCE,
                ROUTE_BINDING
            )
        );

        vm.expectEmit(true, true, true, true, address(vault));
        emit WnokBridgeVaultV1.ERC20BridgeDepositedV2(
            expectedDepositId,
            depositor,
            recipientHash,
            PFTL_RECIPIENT,
            500,
            NONCE,
            ROUTE_BINDING,
            block.chainid,
            address(vault),
            address(wnok)
        );
        vm.prank(depositor);
        bytes32 actualDepositId = vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);

        assertEq(actualDepositId, expectedDepositId);
        assertTrue(vault.depositSeen(expectedDepositId));
        assertEq(wnok.balanceOf(depositor), 0);
        assertEq(wnok.balanceOf(address(vault)), 500);
    }

    function test_revertIf_depositIsReplayed() public {
        vm.prank(depositor);
        bytes32 depositId = vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);

        vm.expectRevert(abi.encodeWithSelector(WnokBridgeVaultV1.DuplicateDeposit.selector, depositId));
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);
    }

    function test_revertIf_routeBindingIsMissing() public {
        vm.expectRevert(WnokBridgeVaultV1.RouteBindingRequired.selector);
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, bytes32(0));
    }

    function test_revertIf_routeBindingDiffersFromGovernedRoute() public {
        bytes32 wrongRoute = keccak256("wrong-route");
        vm.expectRevert(
            abi.encodeWithSelector(WnokBridgeVaultV1.RouteBindingMismatch.selector, ROUTE_BINDING, wrongRoute)
        );
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, wrongRoute);
    }

    function test_revertIf_routeIsRebound() public {
        vm.expectRevert(abi.encodeWithSelector(WnokBridgeVaultV1.RouteAlreadyBound.selector, ROUTE_BINDING));
        vault.bindRoute(keccak256("replacement-route"));
    }

    function test_revertIf_routeIsNotBound() public {
        WnokBridgeVaultV1 unbound =
            new WnokBridgeVaultV1(IWnokBridgeTokenV1(address(wnok)), verifier, address(wnok).codehash, address(this));
        vm.expectRevert(WnokBridgeVaultV1.RouteNotBound.selector);
        vm.prank(depositor);
        unbound.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);
    }

    function test_revertIf_vaultDoesNotHaveTransferRole() public {
        wnok.revokeRole(Roles.TRANSFER_FROM_ROLE, address(vault));

        vm.expectRevert();
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);

        assertEq(wnok.balanceOf(depositor), 500);
        assertEq(wnok.balanceOf(address(vault)), 0);
    }

    function test_revertIf_depositorDidNotApproveVault() public {
        vm.prank(depositor);
        wnok.approve(address(vault), 0);

        vm.expectRevert();
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);

        assertEq(wnok.balanceOf(depositor), 500);
        assertEq(wnok.balanceOf(address(vault)), 0);
    }

    function test_releaseConsumesProofAndTransfersExactWnok() public {
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);

        bytes32 withdrawalId = keccak256("pnok-withdrawal-1");
        bytes32 burnTxId = keccak256("pnok-burn-1");
        bytes32 packetDigest = keccak256("pnok-packet-1");
        bytes memory publicValues = abi.encode(recipient, uint256(10), withdrawalId, burnTxId, packetDigest);

        bytes32 returned = vault.release(publicValues, bytes("controlled-pnok-proof"));

        assertEq(returned, withdrawalId);
        assertTrue(vault.consumedWithdrawalIdCommitment(withdrawalId));
        assertTrue(vault.consumedBurnTxIdCommitment(burnTxId));
        assertEq(wnok.balanceOf(address(vault)), 490);
        assertEq(wnok.balanceOf(recipient), 10);

        vm.expectRevert();
        vault.release(publicValues, bytes("controlled-pnok-proof"));
        assertEq(wnok.balanceOf(recipient), 10);
    }

    function test_revertIf_releaseRecipientIsNotAllowlisted() public {
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);

        bytes memory publicValues = abi.encode(
            outsider, uint256(10), keccak256("pnok-withdrawal-2"), keccak256("pnok-burn-2"), keccak256("pnok-packet-2")
        );
        vm.expectRevert(abi.encodeWithSelector(WnokBridgeVaultV1.RecipientNotAllowlisted.selector, outsider));
        vault.release(publicValues, bytes("controlled-pnok-proof"));

        assertEq(wnok.balanceOf(address(vault)), 500);
        assertEq(wnok.balanceOf(outsider), 0);
    }

    function test_pauseStopsDepositsAndReleases() public {
        vault.setPaused(true);

        vm.expectRevert(WnokBridgeVaultV1.VaultPaused.selector);
        vm.prank(depositor);
        vault.depositV2(500, PFTL_RECIPIENT, NONCE, ROUTE_BINDING);

        vm.expectRevert(WnokBridgeVaultV1.VaultPaused.selector);
        vault.release("", "");
    }

    function test_revertIf_constructorTokenCodeHashDoesNotMatch() public {
        vm.expectRevert();
        new WnokBridgeVaultV1(IWnokBridgeTokenV1(address(wnok)), verifier, keccak256("wrong-code-hash"), address(this));
    }
}
