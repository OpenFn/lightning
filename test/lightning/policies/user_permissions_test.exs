defmodule Lightning.Policies.UserPermissionsTest do
  @moduledoc """
  User permissions determine what a user can and cannot do across a Lightning
  instance. Note that users have a `role` which is either `superuser` or
  `user`. A superuser is assumed to have full infrastructure and database
  access across the instance/deployment of Lightning, and a user does not.

  Typically, there is only one superuser per deployment of Lightning.

  Regular users have full control over their own OAuth clients, but cannot
  modify other users' clients. Credentials are decided by
  `Lightning.Policies.Credentials`. All other resources in Lightning are under
  the control of Project User Permissions and are demonstrated in the
  ProjectUserPermissionsTest.
  """
  use Lightning.DataCase, async: true

  import Lightning.AccountsFixtures

  alias Lightning.Policies.Permissions
  alias Lightning.Policies.Users

  setup do
    %{
      superuser: superuser_fixture(),
      user: user_fixture(),
      other_user: user_fixture()
    }
  end

  describe "Users" do
    test "can edit and delete their own OAuth clients and delete their own accounts and api tokens",
         %{
           user: user
         } do
      api_token =
        build(:user_token, user: user)
        |> with_personal_access_token()
        |> insert()

      client = insert(:oauth_client, user: user)

      assert Users |> Permissions.can?(:edit_credential, user, client)
      assert Users |> Permissions.can?(:delete_account, user, user)
      assert Users |> Permissions.can?(:delete_api_token, user, api_token.token)
      assert Users |> Permissions.can?(:delete_credential, user, client)
    end

    test "cannot access admin space, edit or delete other users' OAuth clients, or delete other users' accounts and api tokens",
         %{
           user: user,
           other_user: other_user
         } do
      api_token =
        build(:user_token, user: other_user)
        |> with_personal_access_token()
        |> insert()

      client = insert(:oauth_client, user: other_user)

      refute Users |> Permissions.can?(:access_admin_space, user)
      refute Users |> Permissions.can?(:edit_credential, user, client)
      refute Users |> Permissions.can?(:delete_account, user, other_user)
      refute Users |> Permissions.can?(:delete_api_token, user, api_token.token)
      refute Users |> Permissions.can?(:delete_credential, user, client)
    end
  end

  describe "Superusers" do
    test "can access admin space and delete their own accounts and api tokens",
         %{
           superuser: superuser
         } do
      api_token =
        build(:user_token, user: superuser)
        |> with_personal_access_token()
        |> insert()

      assert Users |> Permissions.can?(:access_admin_space, superuser)
      assert Users |> Permissions.can?(:delete_account, superuser, superuser)

      assert Users
             |> Permissions.can?(:delete_api_token, superuser, api_token.token)
    end

    test "cannot edit or delete other users' OAuth clients, or delete other users' accounts and api tokens",
         %{
           superuser: superuser,
           other_user: other_user
         } do
      api_token =
        build(:user_token, user: other_user)
        |> with_personal_access_token()
        |> insert()

      client = insert(:oauth_client, user: other_user)

      refute Users |> Permissions.can?(:edit_credential, superuser, client)
      refute Users |> Permissions.can?(:delete_account, superuser, other_user)

      refute Users
             |> Permissions.can?(:delete_api_token, superuser, api_token.token)

      refute Users |> Permissions.can?(:delete_credential, superuser, client)
    end
  end

  describe "the users API" do
    test "is for an operator holding the grant each action needs" do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      reader =
        Lightning.Scope.new(%{account | grants: MapSet.new(["users:read"])})

      assert Users.authorize(:read_users, reader, nil) == true

      assert Users.authorize(:write_users, reader, nil) ==
               {:error, {:insufficient_scope, "users:write"}}
    end

    test "is refused to a person, even a superuser" do
      for user <- [insert(:user), insert(:user, role: :superuser)] do
        scope = Lightning.Scope.new(user)

        assert Users.authorize(:read_users, scope, nil) == false
        assert Users.authorize(:write_users, scope, nil) == false
      end
    end

    test "is decided before any target, so a person never passes the first check" do
      scope = Lightning.Scope.new(insert(:user, role: :superuser))

      assert Permissions.permit(:users, :read_users, scope) ==
               {:error, :forbidden}

      assert Permissions.permit(:users, :write_users, scope) ==
               {:error, :forbidden}
    end

    test "before any target, a service account passes with the grant and hears which one it lacks" do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      reader =
        Lightning.Scope.new(%{account | grants: MapSet.new(["users:read"])})

      assert Permissions.permit(:users, :read_users, reader) == :ok

      assert Permissions.permit(:users, :write_users, reader) ==
               {:error, {:insufficient_scope, "users:write"}}
    end
  end

  describe "revoking a token through the API" do
    test "lets a person revoke their own token, and no one else's" do
      user = insert(:user)
      scope = Lightning.Scope.new(user)

      own = insert(:user_token, user: user, context: "api")
      someone_elses = insert(:user_token, user: insert(:user), context: "api")

      assert Users.authorize(:delete_api_token, scope, :before_target)
      assert Users.authorize(:delete_api_token, scope, own)
      refute Users.authorize(:delete_api_token, scope, someone_elses)
      refute Users.authorize(:delete_api_token, scope, nil)
    end
  end
end
