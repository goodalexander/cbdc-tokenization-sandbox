// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.29;

import {GlobalRegistry} from "@common/GlobalRegistry.sol";
import {ControlledPnokReleaseVerifierV1} from "@norges-bank/ControlledPnokReleaseVerifierV1.sol";
import {WnokBridgeVaultV1} from "@norges-bank/WnokBridgeVaultV1.sol";
import {RegistryScript} from "../common/RegistryScript.sol";

/// @notice One-shot post-deployment binding for the controlled pNOK route.
/// @dev Run only after PFTL has produced the canonical route binding from the
/// deployed token, verifier, and vault identities. Both contracts fail closed
/// before this operation, and both reject every later replacement attempt.
contract PnokRouteBindScript is RegistryScript {
    function run() public {
        uint256 ownerKey = vm.envUint("PK_NORGES_BANK");
        address owner = vm.addr(ownerKey);
        address registryAddr = vm.envAddress("REGISTRY_ADDR");
        bytes32 routeBinding = vm.envBytes32("PNOK_ROUTE_BINDING");

        _ensureRegistry(registryAddr, owner);
        GlobalRegistry registry = GlobalRegistry(registryAddr);
        ControlledPnokReleaseVerifierV1 verifier = ControlledPnokReleaseVerifierV1(
            registry.getContract(vm.envString("PNOK_CONTROLLED_VERIFIER_CONTRACT_NAME"))
        );
        WnokBridgeVaultV1 vault = WnokBridgeVaultV1(registry.getContract(vm.envString("PNOK_WNOK_VAULT_CONTRACT_NAME")));

        vm.startBroadcast(ownerKey);
        verifier.bindRoute(routeBinding);
        vault.bindRoute(routeBinding);
        vm.stopBroadcast();

        require(verifier.routeBinding() == routeBinding, "verifier route binding mismatch");
        require(vault.routeBinding() == routeBinding, "vault route binding mismatch");
    }
}
