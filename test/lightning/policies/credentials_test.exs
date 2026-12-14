defmodule Lightning.Policies.CredentialsTest do
  @moduledoc """
  Tests for credential-specific authorization policies.

  These tests ensure that keychain credential operations are properly restricted
  to users with appropriate project roles (owner/admin) and that unauthorized
  users cannot perform these operations.
  """
  use Lightning.DataCase, async: true

  alias Lightning.Policies.Credentials

  defp get_project_user(project, user) do
    Enum.find(project.project_users, &(&1.user_id == user.id))
  end

  setup tags do
    viewer = insert(:user)
    admin = insert(:user)
    owner = insert(:user)
    editor = insert(:user)
    intruder = insert(:user)
    support_user = insert(:user, support_user: true)

    project =
      insert(:project,
        allow_support_access: tags[:allow_support_access],
        project_users: [
          %{user_id: viewer.id, role: :viewer},
          %{user_id: editor.id, role: :editor},
          %{user_id: admin.id, role: :admin},
          %{user_id: owner.id, role: :owner}
        ]
      )

    keychain_credential =
      insert(:keychain_credential,
        project: project,
        created_by: owner
      )

    # Scheduling deletion removes no membership rows, so owner/admin/support
    # still hold real project_users rows (or support access) on this project.
    scheduled_project =
      insert(:project,
        allow_support_access: tags[:allow_support_access],
        project_users: [
          %{user_id: viewer.id, role: :viewer},
          %{user_id: editor.id, role: :editor},
          %{user_id: admin.id, role: :admin},
          %{user_id: owner.id, role: :owner}
        ],
        scheduled_deletion: DateTime.utc_now() |> DateTime.add(7, :day)
      )

    scheduled_keychain_credential =
      insert(:keychain_credential,
        project: scheduled_project,
        created_by: owner
      )

    %{
      project: project,
      keychain_credential: keychain_credential,
      scheduled_project: scheduled_project,
      scheduled_keychain_credential: scheduled_keychain_credential,
      viewer: viewer,
      admin: admin,
      owner: owner,
      editor: editor,
      intruder: intruder,
      support_user: support_user
    }
  end

  describe "KeychainCredential creation" do
    test "owners can create keychain credentials", %{
      project: project,
      owner: owner
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :create_keychain_credential,
               owner,
               project
             )
    end

    test "admins can create keychain credentials", %{
      project: project,
      admin: admin
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :create_keychain_credential,
               admin,
               project
             )
    end

    test "editors cannot create keychain credentials", %{
      project: project,
      editor: editor
    } do
      project_user = get_project_user(project, editor)

      refute Credentials
             |> Bodyguard.permit?(
               :create_keychain_credential,
               editor,
               %{project_user: project_user, project: project}
             )
    end

    test "viewers cannot create keychain credentials", %{
      project: project,
      viewer: viewer
    } do
      project_user = get_project_user(project, viewer)

      refute Credentials
             |> Bodyguard.permit?(
               :create_keychain_credential,
               viewer,
               %{project_user: project_user, project: project}
             )
    end

    test "non-project members cannot create keychain credentials", %{
      project: project,
      intruder: intruder
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :create_keychain_credential,
               intruder,
               project
             )
    end

    @tag allow_support_access: true
    test "support users can create keychain credentials", %{
      project: project,
      support_user: support_user
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :create_keychain_credential,
               support_user,
               project
             )
    end
  end

  describe "KeychainCredential editing" do
    test "owners can edit keychain credentials", %{
      keychain_credential: keychain_credential,
      owner: owner
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :edit_keychain_credential,
               owner,
               keychain_credential
             )
    end

    test "admins can edit keychain credentials", %{
      keychain_credential: keychain_credential,
      admin: admin
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :edit_keychain_credential,
               admin,
               keychain_credential
             )
    end

    test "editors cannot edit keychain credentials", %{
      keychain_credential: keychain_credential,
      editor: editor
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :edit_keychain_credential,
               editor,
               keychain_credential
             )
    end

    test "viewers cannot edit keychain credentials", %{
      keychain_credential: keychain_credential,
      viewer: viewer
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :edit_keychain_credential,
               viewer,
               keychain_credential
             )
    end

    test "non-project members cannot edit keychain credentials", %{
      keychain_credential: keychain_credential,
      intruder: intruder
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :edit_keychain_credential,
               intruder,
               keychain_credential
             )
    end

    test "refuses a support user on a project that has not allowed support access",
         %{
           keychain_credential: keychain_credential,
           support_user: support_user
         } do
      for action <- [
            :edit_keychain_credential,
            :delete_keychain_credential,
            :view_keychain_credential
          ] do
        refute Credentials
               |> Bodyguard.permit?(action, support_user, keychain_credential),
               "#{action} was granted without allow_support_access"
      end
    end

    @tag allow_support_access: true
    test "support users can edit keychain credentials", %{
      keychain_credential: keychain_credential,
      support_user: support_user
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :edit_keychain_credential,
               support_user,
               keychain_credential
             )
    end

    # An explicit membership row decides, exactly as it does in
    # Lightning.Policies.ProjectUsers. Support access stands in for someone with
    # no row; it must not upgrade a row that was deliberately set low, or
    # "this person is read-only here" could not be expressed at all.
    @tag allow_support_access: true
    test "refuses a support user pinned to a viewer role, even with support access",
         %{
           project: project,
           keychain_credential: keychain_credential,
           support_user: support_user
         } do
      insert(:project_user, project: project, user: support_user, role: :viewer)

      for action <- [
            :edit_keychain_credential,
            :delete_keychain_credential,
            :view_keychain_credential
          ] do
        refute Credentials
               |> Bodyguard.permit?(action, support_user, keychain_credential),
               "#{action} was granted to a support user holding a :viewer row"
      end
    end
  end

  describe "KeychainCredential deletion" do
    test "owners can delete keychain credentials", %{
      keychain_credential: keychain_credential,
      owner: owner
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :delete_keychain_credential,
               owner,
               keychain_credential
             )
    end

    test "admins can delete keychain credentials", %{
      keychain_credential: keychain_credential,
      admin: admin
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :delete_keychain_credential,
               admin,
               keychain_credential
             )
    end

    test "editors cannot delete keychain credentials", %{
      keychain_credential: keychain_credential,
      editor: editor
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :delete_keychain_credential,
               editor,
               keychain_credential
             )
    end

    test "viewers cannot delete keychain credentials", %{
      keychain_credential: keychain_credential,
      viewer: viewer
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :delete_keychain_credential,
               viewer,
               keychain_credential
             )
    end

    test "non-project members cannot delete keychain credentials", %{
      keychain_credential: keychain_credential,
      intruder: intruder
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :delete_keychain_credential,
               intruder,
               keychain_credential
             )
    end

    @tag allow_support_access: true
    test "support users can delete keychain credentials", %{
      keychain_credential: keychain_credential,
      support_user: support_user
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :delete_keychain_credential,
               support_user,
               keychain_credential
             )
    end
  end

  describe "KeychainCredential viewing" do
    test "owners can view keychain credentials", %{
      keychain_credential: keychain_credential,
      owner: owner
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :view_keychain_credential,
               owner,
               keychain_credential
             )
    end

    test "admins can view keychain credentials", %{
      keychain_credential: keychain_credential,
      admin: admin
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :view_keychain_credential,
               admin,
               keychain_credential
             )
    end

    test "editors cannot view keychain credentials", %{
      keychain_credential: keychain_credential,
      editor: editor
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :view_keychain_credential,
               editor,
               keychain_credential
             )
    end

    test "viewers cannot view keychain credentials", %{
      keychain_credential: keychain_credential,
      viewer: viewer
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :view_keychain_credential,
               viewer,
               keychain_credential
             )
    end

    test "non-project members cannot view keychain credentials", %{
      keychain_credential: keychain_credential,
      intruder: intruder
    } do
      refute Credentials
             |> Bodyguard.permit?(
               :view_keychain_credential,
               intruder,
               keychain_credential
             )
    end

    @tag allow_support_access: true
    test "support users can view keychain credentials", %{
      keychain_credential: keychain_credential,
      support_user: support_user
    } do
      assert Credentials
             |> Bodyguard.permit?(
               :view_keychain_credential,
               support_user,
               keychain_credential
             )
    end
  end

  defp keychain_action_cases(
         allowed_project,
         refused_project,
         allowed_kc,
         refused_kc
       ) do
    [
      {:create_keychain_credential, allowed_project, refused_project},
      {:edit_keychain_credential, allowed_kc, refused_kc},
      {:delete_keychain_credential, allowed_kc, refused_kc},
      {:view_keychain_credential, allowed_kc, refused_kc}
    ]
  end

  describe "a project scheduled for deletion" do
    test "refuses every keychain-credential action for :owner and :admin", %{
      project: project,
      scheduled_project: scheduled_project,
      keychain_credential: keychain_credential,
      scheduled_keychain_credential: scheduled_keychain_credential,
      owner: owner,
      admin: admin
    } do
      cases =
        keychain_action_cases(
          project,
          scheduled_project,
          keychain_credential,
          scheduled_keychain_credential
        )

      for actor <- [owner, admin], {action, live, scheduled} <- cases do
        # Control: the same actor CAN act on a live project, so every
        # refusal below is about the project's lifecycle, not the role.
        assert Credentials |> Bodyguard.permit?(action, actor, live),
               "#{action} was refused on a live project"

        refute Credentials |> Bodyguard.permit?(action, actor, scheduled),
               "#{action} was granted on a project scheduled for deletion"
      end
    end

    @tag allow_support_access: true
    test "refuses every keychain-credential action for a support user", %{
      project: project,
      scheduled_project: scheduled_project,
      keychain_credential: keychain_credential,
      scheduled_keychain_credential: scheduled_keychain_credential,
      support_user: support_user
    } do
      cases =
        keychain_action_cases(
          project,
          scheduled_project,
          keychain_credential,
          scheduled_keychain_credential
        )

      for {action, live, scheduled} <- cases do
        assert Credentials |> Bodyguard.permit?(action, support_user, live),
               "#{action} was refused on a live project"

        refute Credentials
               |> Bodyguard.permit?(action, support_user, scheduled),
               "#{action} was granted on a project scheduled for deletion"
      end
    end
  end

  describe "a project that requires MFA" do
    setup tags do
      enrolled = tags[:enrolled] == true

      owner = insert(:user, mfa_enabled: enrolled)
      admin = insert(:user, mfa_enabled: enrolled)
      support_user = insert(:user, support_user: true, mfa_enabled: enrolled)

      members = [
        %{user_id: owner.id, role: :owner},
        %{user_id: admin.id, role: :admin}
      ]

      unrestricted_project =
        insert(:project, allow_support_access: true, project_users: members)

      mfa_project =
        insert(:project,
          requires_mfa: true,
          allow_support_access: true,
          project_users: members
        )

      %{
        unrestricted_project: unrestricted_project,
        unrestricted_keychain_credential:
          insert(:keychain_credential,
            project: unrestricted_project,
            created_by: owner
          ),
        mfa_project: mfa_project,
        mfa_keychain_credential:
          insert(:keychain_credential, project: mfa_project, created_by: owner),
        mfa_owner: owner,
        mfa_admin: admin,
        mfa_support_user: support_user
      }
    end

    test "refuses every keychain-credential action for an unenrolled owner, admin or support user",
         %{
           unrestricted_project: unrestricted_project,
           mfa_project: mfa_project,
           unrestricted_keychain_credential: unrestricted_kc,
           mfa_keychain_credential: mfa_kc,
           mfa_owner: owner,
           mfa_admin: admin,
           mfa_support_user: support_user
         } do
      cases =
        keychain_action_cases(
          unrestricted_project,
          mfa_project,
          unrestricted_kc,
          mfa_kc
        )

      actors = [
        {"an owner", owner},
        {"an admin", admin},
        {"a support user", support_user}
      ]

      for {label, actor} <- actors,
          {action, unrestricted, mfa_required} <- cases do
        # Control: the same unenrolled actor CAN act on a project that does
        # not require MFA, so every refusal below is about the requirement and
        # not about the role. A support user is bound as much as a member is:
        # the requirement is about the human, not the membership row.
        assert Credentials |> Bodyguard.permit?(action, actor, unrestricted),
               "#{action} was refused to #{label} on a project that does not require MFA"

        refute Credentials |> Bodyguard.permit?(action, actor, mfa_required),
               "#{action} was granted to #{label} who has not enrolled in MFA"
      end
    end

    @tag enrolled: true
    test "allows every keychain-credential action once the owner or admin has enrolled",
         %{
           mfa_project: mfa_project,
           mfa_keychain_credential: mfa_kc,
           mfa_owner: owner,
           mfa_admin: admin
         } do
      cases = keychain_action_cases(mfa_project, mfa_project, mfa_kc, mfa_kc)

      for actor <- [owner, admin], {action, subject, _} <- cases do
        assert Credentials |> Bodyguard.permit?(action, actor, subject),
               "#{action} was refused to an actor who has enrolled in MFA"
      end
    end
  end

  describe "Credential ownership" do
    setup do
      owner = insert(:user)

      %{
        owner: owner,
        credential: insert(:credential, user: owner),
        superuser: insert(:user, role: :superuser),
        other_user: insert(:user)
      }
    end

    test "the owner can edit and delete their credential", %{
      owner: owner,
      credential: credential
    } do
      assert Credentials
             |> Bodyguard.permit?(:edit_credential, owner, credential)

      assert Credentials
             |> Bodyguard.permit?(:delete_credential, owner, credential)
    end

    test "anyone else, a superuser included, can do neither", %{
      credential: credential,
      superuser: superuser,
      other_user: other_user
    } do
      for user <- [superuser, other_user],
          action <- [:edit_credential, :delete_credential] do
        refute Credentials |> Bodyguard.permit?(action, user, credential),
               "#{action} was granted to someone who does not own the credential"
      end
    end

    test "a role in a project the credential is linked to grants neither", %{
      owner: owner
    } do
      [admin, editor, viewer] = insert_list(3, :user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin},
            %{user: editor, role: :editor},
            %{user: viewer, role: :viewer}
          ]
        )

      credential = insert(:credential, user: owner)
      insert(:project_credential, project: project, credential: credential)

      for user <- [admin, editor, viewer],
          action <- [:edit_credential, :delete_credential] do
        refute Credentials |> Bodyguard.permit?(action, user, credential),
               "#{action} was granted through a project role"
      end
    end

    test "linking to a project takes an owner, admin or editor there, or a service account" do
      [owner, admin, editor, viewer, outsider] = insert_list(5, :user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin},
            %{user: editor, role: :editor},
            %{user: viewer, role: :viewer}
          ]
        )

      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      account = %{account | grants: MapSet.new(["credentials:write"])}

      may_link? =
        &Bodyguard.permit?(
          Lightning.Policies.ProjectUsers,
          :create_project_credential,
          &1,
          project
        )

      assert Enum.map(
               [owner, admin, editor, viewer, outsider, account],
               may_link?
             ) ==
               [true, true, true, false, false, true]
    end

    test "a service account without credentials:write cannot link to a project" do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      account = %{account | grants: MapSet.new(["projects:write"])}

      assert Lightning.Policies.ProjectUsers.authorize(
               :create_project_credential,
               account,
               insert(:project)
             ) == {:error, {:insufficient_scope, "credentials:write"}}
    end

    test "only the owner and an operator may see a credential's environments, never a project role",
         %{owner: owner, credential: credential, superuser: superuser} do
      viewer = insert(:user)

      project =
        insert(:project,
          allow_support_access: true,
          project_users: [%{user: viewer, role: :admin}]
        )

      insert(:project_credential, project: project, credential: credential)

      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      operator = %{account | grants: MapSet.new(["credentials:write"])}
      support = insert(:user, support_user: true)

      assert Enum.map(
               [owner, operator, viewer, support, superuser],
               &Credentials.authorize(
                 :see_credential_environments,
                 &1,
                 credential
               )
             ) == [true, true, false, false, false]
    end

    test "a service account can write any credential but never delete one", %{
      credential: credential
    } do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      account = %{account | grants: MapSet.new(["credentials:write"])}

      assert Credentials
             |> Bodyguard.permit?(:edit_credential, account, credential)

      refute Credentials
             |> Bodyguard.permit?(:delete_credential, account, credential)
    end

    test "only an operator may name another owner, and only with the grant" do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      operator = %{account | grants: MapSet.new(["credentials:write"])}
      bare = %{account | grants: MapSet.new(["projects:write"])}

      assert Credentials.authorize(:name_credential_owner, operator, nil) == true

      assert Credentials.authorize(:name_credential_owner, insert(:user), nil) ==
               false

      assert Credentials.authorize(:name_credential_owner, bare, nil) ==
               {:error, {:insufficient_scope, "credentials:write"}}

      assert Credentials.authorize(:list_credentials, insert(:user), nil) == true

      assert Credentials.authorize(:edit_credential, bare, insert(:credential)) ==
               {:error, {:insufficient_scope, "credentials:write"}}
    end

    test "only a person may list their credentials or create one for themselves; an operator may create one for a person" do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      operator = %{account | grants: MapSet.new(["credentials:write"])}
      person = insert(:user)

      assert Credentials.authorize(:list_credentials, person, nil) == true

      assert Credentials.authorize(
               :create_credential,
               person,
               %Lightning.Credentials.Credential{user_id: person.id}
             ) == true

      assert Credentials.authorize(
               :create_credential,
               person,
               %Lightning.Credentials.Credential{user_id: insert(:user).id}
             ) == false

      assert Credentials.authorize(:list_credentials, operator, nil) == false

      assert Credentials.authorize(
               :create_credential,
               operator,
               %Lightning.Credentials.Credential{user_id: operator.id}
             ) == false

      assert Credentials.authorize(
               :create_credential,
               operator,
               %Lightning.Credentials.Credential{user_id: person.id}
             ) == true
    end
  end

  describe "asked about the instance, with no credential" do
    test "only an operator with the grant may see every credential, and nobody may delete every credential" do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      callers = [
        %{account | grants: MapSet.new(["credentials:write"])},
        %{account | grants: MapSet.new(["projects:write"])},
        insert(:user),
        insert(:user, role: :superuser)
      ]

      answers =
        for caller <- callers do
          scope = Lightning.Scope.new(caller)

          {Credentials.authorize(:see_credential, scope, nil),
           Credentials.authorize(:delete_credential, scope, nil)}
        end

      assert answers == [
               {true, false},
               {{:error, {:insufficient_scope, "credentials:write"}},
                {:error, {:insufficient_scope, "credentials:write"}}},
               {false, false},
               {false, false}
             ]
    end
  end

  describe "a credential scheduled for deletion" do
    setup do
      owner = insert(:user)

      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      credential =
        insert(:credential,
          user: owner,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      %{
        owner: owner,
        operator: %{account | grants: MapSet.new(["credentials:write"])},
        bare: %{account | grants: MapSet.new(["projects:write"])},
        credential: Repo.preload(credential, :project_credentials)
      }
    end

    test "refuses editing with scheduled_for_deletion to a caller who may edit it",
         %{owner: owner, operator: operator, credential: credential} do
      for actor <- [owner, operator] do
        assert Credentials.authorize(:edit_credential, actor, credential) ==
                 {:error, :scheduled_for_deletion}
      end
    end

    test "tells anyone else only what it would tell them before the schedule",
         %{bare: bare, credential: credential} do
      assert Credentials.authorize(:edit_credential, insert(:user), credential) ==
               false

      assert Credentials.authorize(:edit_credential, bare, credential) ==
               {:error, {:insufficient_scope, "credentials:write"}}
    end

    test "still lets the owner see it and delete it", %{
      owner: owner,
      credential: credential
    } do
      assert Credentials.authorize(
               :see_credential,
               Lightning.Scope.new(owner),
               credential
             ) == true

      assert Credentials.authorize(:delete_credential, owner, credential) ==
               true
    end
  end
end
