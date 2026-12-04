// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @dev Test-only standard ERC20 with configurable decimals (6 for USDC/EURC).
contract MockERC20 is ERC20 {
    uint8 private immutable _dec;

    constructor(string memory n, string memory s, uint8 d) ERC20(n, s) {
        _dec = d;
    }

    function decimals() public view override returns (uint8) {
        return _dec;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev USDT-style token: approve/transfer/transferFrom return NO bool, and approve
///      reverts when changing a non-zero allowance to another non-zero value.
contract MockUSDTLike {
    string public name = "Tether-like";
    string public symbol = "USDTL";
    uint8 public decimals = 6;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 value) external {
        require(!(value != 0 && allowance[msg.sender][spender] != 0), "USDT: reset allowance first");
        allowance[msg.sender][spender] = value;
    }

    function transfer(address to, uint256 value) external {
        require(balanceOf[msg.sender] >= value, "USDT: balance");
        balanceOf[msg.sender] -= value;
        balanceOf[to] += value;
    }

    function transferFrom(address from, address to, uint256 value) external {
        require(balanceOf[from] >= value, "USDT: balance");
        uint256 a = allowance[from][msg.sender];
        require(a >= value, "USDT: allowance");
        allowance[from][msg.sender] = a - value;
        balanceOf[from] -= value;
        balanceOf[to] += value;
    }
}

/// @dev Partial-allowance-consuming yield target: pulls tokens from the caller via
///      transferFrom. If `half` is true it only consumes half of the requested amount,
///      leaving a residual allowance behind.
contract MockPuller {
    using SafeERC20 for IERC20;

    function pull(address token, uint256 amount, bool half) external {
        IERC20(token).safeTransferFrom(msg.sender, address(this), half ? amount / 2 : amount);
    }
}

/// @dev Campaign stand-in whose contribute() only consumes half of the allowance.
contract MockPartialCampaign {
    using SafeERC20 for IERC20;

    address public immutable token;

    constructor(address t) {
        token = t;
    }

    function contribute(uint256 amount) external {
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount / 2);
    }
}
