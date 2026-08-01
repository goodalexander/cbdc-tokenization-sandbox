// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.29;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface IWnokBridgeTokenV1 {
    function balanceOf(address account) external view returns (uint256);

    function transfer(address to, uint256 amount) external returns (bool);

    function transferFrom(address from, address to, uint256 amount) external returns (bool);

    function allowlistQuery(address account) external view returns (bool);
}

/// @notice Verifies one finalized PFTL pNOK burn and consumes its proof
/// nullifier. Controlled-checkpoint and proof-native implementations share
/// this boundary but must use different route epochs and verifier bytecode.
interface IPnokReleaseVerifierV1 {
    function verifyAndConsume(bytes calldata publicValues, bytes calldata proofBytes)
        external
        returns (
            address recipient,
            uint256 amount,
            bytes32 withdrawalIdCommitment,
            bytes32 burnTxIdCommitment,
            bytes32 packetDigest
        );
}

/// @title WNOK bridge vault for WNOK-backed pNOK on PFTL
/// @notice Locks exact WNOK units behind recipient- and route-bound deposits,
/// then releases WNOK only after an activated PFTL verifier accepts the exact
/// pNOK burn packet.
/// @dev WNOK has zero decimals, so one locked WNOK unit backs one pNOK unit.
/// This vault must be allowlisted on WNOK and hold TRANSFER_FROM_ROLE, while
/// each depositor must still explicitly approve the amount being deposited.
contract WnokBridgeVaultV1 is ReentrancyGuard {
    error NotOwner();
    error ZeroAddress(bytes32 field);
    error InvalidTokenCodeHash(bytes32 expected, bytes32 actual);
    error VaultPaused();
    error InvalidAmount();
    error RecipientTextEmpty();
    error RecipientTextTooLong(uint256 length);
    error RouteBindingRequired();
    error RouteNotBound();
    error RouteAlreadyBound(bytes32 routeBinding);
    error RouteBindingMismatch(bytes32 expected, bytes32 actual);
    error DuplicateDeposit(bytes32 depositId);
    error WithdrawalAlreadyConsumed(bytes32 withdrawalIdCommitment);
    error BurnAlreadyConsumed(bytes32 burnTxIdCommitment);
    error RecipientNotAllowlisted(address recipient);
    error TokenTransferFailed();
    error TokenTransferFromFailed();
    error UnexpectedTokenBalanceDelta(uint256 expected, uint256 actual);

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event PausedSet(bool paused);
    event RouteBound(bytes32 indexed routeBinding);
    event ERC20BridgeDepositedV2(
        bytes32 indexed depositId,
        address indexed depositor,
        bytes32 indexed pftlRecipientHash,
        string pftlRecipient,
        uint256 amount,
        bytes32 nonce,
        bytes32 routeBinding,
        uint256 sourceChainId,
        address vault,
        address token
    );
    event PnokWithdrawalReleased(
        bytes32 indexed withdrawalIdCommitment,
        bytes32 indexed burnTxIdCommitment,
        bytes32 indexed packetDigest,
        address recipient,
        uint256 amount
    );

    uint256 public constant MAX_PFTL_RECIPIENT_BYTES = 256;

    IWnokBridgeTokenV1 public immutable wnok;
    IPnokReleaseVerifierV1 public immutable releaseVerifier;
    bytes32 public immutable wnokRuntimeCodeHash;
    address public owner;
    bool public paused;
    bytes32 public routeBinding;

    mapping(bytes32 depositId => bool seen) public depositSeen;
    mapping(bytes32 withdrawalIdCommitment => bool consumed) public consumedWithdrawalIdCommitment;
    mapping(bytes32 burnTxIdCommitment => bool consumed) public consumedBurnTxIdCommitment;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(
        IWnokBridgeTokenV1 wnok_,
        IPnokReleaseVerifierV1 releaseVerifier_,
        bytes32 wnokRuntimeCodeHash_,
        address initialOwner
    ) {
        if (address(wnok_) == address(0)) revert ZeroAddress("wnok");
        if (address(releaseVerifier_) == address(0)) revert ZeroAddress("release_verifier");
        if (initialOwner == address(0)) revert ZeroAddress("owner");

        bytes32 actualCodeHash = address(wnok_).codehash;
        if (wnokRuntimeCodeHash_ == bytes32(0) || actualCodeHash != wnokRuntimeCodeHash_) {
            revert InvalidTokenCodeHash(wnokRuntimeCodeHash_, actualCodeHash);
        }

        wnok = wnok_;
        releaseVerifier = releaseVerifier_;
        wnokRuntimeCodeHash = wnokRuntimeCodeHash_;
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress("owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setPaused(bool paused_) external onlyOwner {
        paused = paused_;
        emit PausedSet(paused_);
    }

    /// @notice Bind deposits to the governed PFTL route after deployment code
    /// hashes are available. Until this one-shot binding is set, no deposit can
    /// lock WNOK in the vault.
    function bindRoute(bytes32 routeBinding_) external onlyOwner {
        if (routeBinding_ == bytes32(0)) revert RouteBindingRequired();
        if (routeBinding != bytes32(0)) revert RouteAlreadyBound(routeBinding);
        routeBinding = routeBinding_;
        emit RouteBound(routeBinding_);
    }

    /// @notice Lock exact WNOK and bind the resulting pNOK claim to a PFTL
    /// recipient and governed route epoch.
    function depositV2(uint256 amount, string calldata pftlRecipient, bytes32 nonce, bytes32 selectedRouteBinding)
        external
        nonReentrant
        returns (bytes32 depositId)
    {
        if (paused) revert VaultPaused();
        if (amount == 0) revert InvalidAmount();

        bytes calldata recipientBytes = bytes(pftlRecipient);
        if (recipientBytes.length == 0) revert RecipientTextEmpty();
        if (recipientBytes.length > MAX_PFTL_RECIPIENT_BYTES) {
            revert RecipientTextTooLong(recipientBytes.length);
        }
        if (selectedRouteBinding == bytes32(0)) revert RouteBindingRequired();
        if (routeBinding == bytes32(0)) revert RouteNotBound();
        if (selectedRouteBinding != routeBinding) revert RouteBindingMismatch(routeBinding, selectedRouteBinding);

        bytes32 recipientHash = keccak256(recipientBytes);
        depositId = keccak256(
            abi.encode(
                "postfiat.erc20_bridge.deposit.v2",
                block.chainid,
                address(this),
                address(wnok),
                msg.sender,
                amount,
                recipientHash,
                nonce,
                selectedRouteBinding
            )
        );
        if (depositSeen[depositId]) revert DuplicateDeposit(depositId);

        // Effects precede the external token call. A failed transfer reverts
        // this marker together with the rest of the transaction.
        depositSeen[depositId] = true;
        uint256 beforeBalance = wnok.balanceOf(address(this));
        if (!wnok.transferFrom(msg.sender, address(this), amount)) {
            revert TokenTransferFromFailed();
        }
        uint256 received = wnok.balanceOf(address(this)) - beforeBalance;
        if (received != amount) revert UnexpectedTokenBalanceDelta(amount, received);

        emit ERC20BridgeDepositedV2(
            depositId,
            msg.sender,
            recipientHash,
            pftlRecipient,
            amount,
            nonce,
            selectedRouteBinding,
            block.chainid,
            address(this),
            address(wnok)
        );
    }

    /// @notice Release exact WNOK after the activated verifier consumes one
    /// finalized pNOK burn proof or controlled-checkpoint authorization.
    function release(bytes calldata publicValues, bytes calldata proofBytes)
        external
        nonReentrant
        returns (bytes32 withdrawalIdCommitment)
    {
        if (paused) revert VaultPaused();

        (
            address recipient,
            uint256 amount,
            bytes32 withdrawalCommitment,
            bytes32 burnCommitment,
            bytes32 packetDigest
        ) = releaseVerifier.verifyAndConsume(publicValues, proofBytes);

        if (recipient == address(0)) revert ZeroAddress("recipient");
        if (amount == 0) revert InvalidAmount();
        if (!wnok.allowlistQuery(recipient)) revert RecipientNotAllowlisted(recipient);
        if (consumedWithdrawalIdCommitment[withdrawalCommitment]) {
            revert WithdrawalAlreadyConsumed(withdrawalCommitment);
        }
        if (consumedBurnTxIdCommitment[burnCommitment]) {
            revert BurnAlreadyConsumed(burnCommitment);
        }

        consumedWithdrawalIdCommitment[withdrawalCommitment] = true;
        consumedBurnTxIdCommitment[burnCommitment] = true;

        uint256 vaultBefore = wnok.balanceOf(address(this));
        uint256 recipientBefore = wnok.balanceOf(recipient);
        if (!wnok.transfer(recipient, amount)) revert TokenTransferFailed();
        uint256 vaultDelta = vaultBefore - wnok.balanceOf(address(this));
        uint256 recipientDelta = wnok.balanceOf(recipient) - recipientBefore;
        if (vaultDelta != amount) revert UnexpectedTokenBalanceDelta(amount, vaultDelta);
        if (recipientDelta != amount) revert UnexpectedTokenBalanceDelta(amount, recipientDelta);

        emit PnokWithdrawalReleased(withdrawalCommitment, burnCommitment, packetDigest, recipient, amount);
        return withdrawalCommitment;
    }
}
