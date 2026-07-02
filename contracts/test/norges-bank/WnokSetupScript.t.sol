// SPDX-License-Identifier: Apache-2.0

pragma solidity ^0.8.29;

import {GlobalRegistry} from "@common/GlobalRegistry.sol";
import {Wnok} from "@norges-bank/Wnok.sol";
import {Tbd} from "@private-bank/Tbd.sol";
import {WnokSetupScript} from "../../script/norges-bank/07_WnokSetup.s.sol";
import {Test} from "forge-std/Test.sol";

contract WnokSetupScriptTest is Test {
    uint256 private constant OWNER_KEY = 0xA11CE;
    uint256 private constant NORDEA_KEY = 0xB0B;
    uint256 private constant DNB_KEY = 0xD0B;
    uint256 private constant GOV_RESERVE_KEY = 0xCAFE;

    string private constant WNOK_NAME = "Wholesale NOK";
    string private constant WNOK_SYMBOL = "WNOK";
    string private constant TBD_NORDEA_NAME = "TBD Nordea";
    string private constant TBD_DNB_NAME = "TBD DNB";

    GlobalRegistry private registry;
    Wnok private wnok;

    function setUp() public {
        address owner = vm.addr(OWNER_KEY);
        address nordea = vm.addr(NORDEA_KEY);
        address dnb = vm.addr(DNB_KEY);
        address govReserve = vm.addr(GOV_RESERVE_KEY);

        registry = new GlobalRegistry();
        wnok = new Wnok(owner, WNOK_NAME, WNOK_SYMBOL);

        Tbd tbdNordea = new Tbd(nordea, nordea, address(wnok), address(0xD0D), TBD_NORDEA_NAME, "TBDN", govReserve);
        Tbd tbdDnb = new Tbd(dnb, dnb, address(wnok), address(0xD0D), TBD_DNB_NAME, "TBDD", address(0));

        registry.setContract(WNOK_NAME, address(wnok));
        registry.setContract(TBD_NORDEA_NAME, address(tbdNordea));
        registry.setContract(TBD_DNB_NAME, address(tbdDnb));

        vm.setEnv("PK_NORGES_BANK", vm.toString(OWNER_KEY));
        vm.setEnv("PK_NORDEA", vm.toString(NORDEA_KEY));
        vm.setEnv("PK_DNB", vm.toString(DNB_KEY));
        vm.setEnv("PK_GOV_RESERVE", vm.toString(GOV_RESERVE_KEY));
        vm.setEnv("REGISTRY_ADDR", vm.toString(address(registry)));
        vm.setEnv("WNOK_CONTRACT_NAME", WNOK_NAME);
        vm.setEnv("TBD_NORDEA_CONTRACT_NAME", TBD_NORDEA_NAME);
        vm.setEnv("TBD_DNB_CONTRACT_NAME", TBD_DNB_NAME);
    }

    function test_Run_AddsCentralBankOperatorToWnokAllowlist() public {
        address owner = vm.addr(OWNER_KEY);
        assertFalse(wnok.allowlistQuery(owner));

        new WnokSetupScript().run();

        assertTrue(wnok.allowlistQuery(owner));
    }
}
